import Foundation

extension FeedResult {
    func choice(_ feed:Subscription)->String {feed.id.uuidString+"/"+id}

    // Keep the source of the strongest evidence, without rewriting other feeds' histories.
    static func uniqueRows(_ feeds:[Subscription],results:[UUID:[FeedResult]])->[UUID:[FeedResult]] {
        var owners=[String:(id:UUID,rank:Int)]()
        for feed in feeds {
            for row in results[feed.id] ?? [] {
                guard let video=row.video else {continue}
                let rank=row.status != .pending ? 5 : row.awaitingTranscription==true ? 4 :
                    row.ignored==true ? 3 : row.error != nil ? 2 : row.waiting ? 1:0
                if rank > (owners[video]?.rank ?? -1) {owners[video]=(feed.id,rank)}
            }
        }
        var output=[UUID:[FeedResult]]()
        for feed in feeds {
            output[feed.id]=(results[feed.id] ?? []).filter{row in
                guard let video=row.video else {return true}
                return owners[video]?.id==feed.id
            }
        }
        return output
    }

    // RSS descriptions and remote enclosures are saved for reading. Only YouTube
    // placeholders can be upgraded by EpisodeWriter in this selection dialog.
    static func rssLinkOnly(_ original:String) -> Bool {
        guard original.hasPrefix("---\n"), let end=original.range(of:"\n---\n") else {return false}
        let fields=original[..<end.lowerBound].split(separator:"\n")
        guard fields.contains(where:{$0.hasPrefix("spark_subscription_key: ")}),
              !fields.contains(where:{ line in
                  ["audio_file:", "video_file:", "media_file:", "spark_transcript:", "spark_subtitles:", "spark_text_source:"]
                      .contains(where:{line.hasPrefix($0)})
              }) else {return false}
        if fields.contains("spark_rss_link: true") || fields.contains("spark_media: private") {return true}
        // Beta 76 saved a generated media footer without a separate collection flag.
        guard let last=original[end.upperBound...].split(separator:"\n").last else {return false}
        return last.hasPrefix("[媒体](<") && last.hasSuffix(">)")
    }

    static func discover(_ entries:[FeedParser.Entry],feed:Subscription,library:LocalLibrary,
                         previous:[FeedResult],index:EpisodeIndex)throws -> [FeedResult] {
        if feed.isYouTube {
            return try VideoRefresh(feed:feed,entries:entries,previous:previous,library:library,index:index).rows
        }
        let history=SubscriptionHistory(feed,library:library)
        let records=history.matching(entries,feed:feed)
        let moved=index.moved(entries,feed:feed)
        let ignored=Set(feed.ignored ?? [])
        var seen=Set<String>()
        var rows=[FeedResult]()
        for entry in entries where seen.insert(entry.identity).inserted {
            let record=records[entry.identity]
            let path=index.savedPath(entry,feed:feed,library:library)
            let known=path != nil || record?.ok==true || moved.contains(entry.identity) || index.known(entry,feed:feed)
            if !known && record?.noContent==true {continue}
            let key=entry.identityHash(feed)
            let shown=feed.withoutKeys(entry)
            var row=FeedResult(shown,path:path ?? key,status:known ? .known:.pending)
            if feed.kind=="播客",let path,let article=library.records[path]?.article,
               article.legacyEntry == nil, article.meta.audio.isEmpty,
               let original=article.originals[path],rssLinkOnly(original) {
                row.status = .link
                row.episodeSparkID = MarkdownIdentity(original).id
                if (try? RSSPodcast.authorizedURL(entry,feed:feed)) == nil { row.vtt=nil }
            }
            row.subscriptionKey=key
            row.link=shown.link
            let ids=entry.ids(for:feed).union([record?.id].compactMap{$0})
            row.ignoreID=record?.id ?? entry.identity
            row.aliases=ids.sorted()
            if !known {
                if record?.waiting==true {row.awaitingTranscription=true}
                else if record != nil || !history.queued.isDisjoint(with:ids) {row.error=record?.error ?? "上次处理未完成"}
                if !ignored.isDisjoint(with:ids) {row.ignored=true}
            }
            rows.append(row)
        }
        let hasHistory=history.records.values.contains{$0.ok} || rows.contains(where:{$0.status != .pending})
        let savedDays=rows.filter{$0.status != .pending}.compactMap{FeedParser.Entry.day($0.published)}
        let historyDays=history.records.values.filter{$0.ok && $0.usableDate}.compactMap{FeedParser.Entry.day($0.entry.published)}
        let anchor=(savedDays+historyDays).max()
        for i in rows.indices where rows[i].status == .pending && rows[i].selectable && rows[i].error==nil {
            if let anchor,let day=FeedParser.Entry.day(rows[i].published) {
                rows[i].older=day<anchor
            } else if hasHistory {
                rows[i].uncertain=true
            } else {rows[i].older=true}
        }
        return rows
    }

    static func checking(_ entries:[FeedParser.Entry],feed:Subscription,library:LocalLibrary,
                         previous:[FeedResult],index:EpisodeIndex)throws -> [FeedResult] {
        var rows=try discover(entries,feed:feed,library:library,previous:previous,index:index)
        guard !feed.isYouTube else {return rows}
        let present=Set(rows.map(\.id))
        rows += previous.filter{$0.status == .pending && !present.contains($0.id)}
        return rows
    }
}

struct SubscriptionPlan:Equatable {
    let feeds:[Subscription]
    let rows:[UUID:[FeedResult]]
    let selected:Set<String>
    let scope:Set<String>
    let mode:EpisodeMode
    let target:ModelConnection
    var dailyTarget:ModelConnection? = nil

    func applying(to feed:Subscription)->Subscription {
        var updated=feed
        var ids=feed.ignored ?? []
        for row in rows[feed.id] ?? [] where row.selectable && row.status == .pending {
            let key=row.choice(feed)
            if selected.contains(key) || (scope.contains(key) && row.ignored == true) {
                let aliases=Set(row.aliases ?? [])
                ids.removeAll{aliases.contains($0) || (row.video != nil && EpisodeIndex.video($0)==row.video)}
            } else if scope.contains(key),row.ignored != true,let id=row.video ?? row.ignoreID {
                if !ids.contains(id) {ids.append(id)}
            }
        }
        if ids != (feed.ignored ?? []) {updated.ignored=ids}
        return updated
    }

    var includesYouTube:Bool {
        feeds.contains { feed in
            feed.isYouTube && (rows[feed.id] ?? []).contains { selected.contains($0.choice(feed)) }
        }
    }

    var preview:String {
        feeds.compactMap { feed -> String? in
            let items=(rows[feed.id] ?? []).filter{selected.contains($0.choice(feed))}
            let skipped=(rows[feed.id] ?? []).filter{$0.selectable && $0.status == .pending && scope.contains($0.choice(feed)) && !selected.contains($0.choice(feed)) && $0.ignored != true}
            let restored=(rows[feed.id] ?? []).filter{$0.ignored==true && (scope.contains($0.choice(feed)) || selected.contains($0.choice(feed)))}
            guard !items.isEmpty || !skipped.isEmpty || !restored.isEmpty else {return nil}
            let captions=items.filter{$0.vtt != nil}.count
            if !feed.isYouTube, feed.kind=="播客", mode == .subtitles, captions>0 {
                let model=target.provider == .local ? target.model : "请切换到本机模型"
                let hosts=([feed.url.host].compactMap{$0}+feed.mediaHosts).joined(separator:"、")
                return "\(feed.title) · \(items.count) 篇 · 下载 \(captions) 份 VTT（仅 \(hosts)）· 本机分段小结 \(model) · 不下载音频 · 忽略 \(skipped.count) · 恢复 \(restored.count)"
            }
            if !feed.isYouTube, feed.kind=="播客" {
                return "\(feed.title) · \(items.count) 期 · 保存节目简介和链接，不下载音频 · 忽略 \(skipped.count) · 恢复 \(restored.count)"
            }
            let missing=feed.isYouTube ? items.count:0
            if feed.isYouTube, !feed.usesEpisodeModel, mode != .link, let dailyTarget {
                let summary = dailyTarget.provider == .local ? "日常摘要 · " + dailyTarget.description :
                    "只保存原稿，日常摘要需在「继续整理」中确认发送至 " + dailyTarget.description
                return "\(feed.title) · \(items.count) 篇 · \(summary) · 忽略 \(skipped.count) · 恢复 \(restored.count)"
            }
            let calls=mode == .link ? 0:items.filter{feed.isYouTube && !(feed.kind=="播客" && $0.short==true)}.count
            let model=calls==0 ? "无需模型":!feed.usesEpisodeModel && target.provider != .local ? "本机整理":target.provider.rawValue+" "+target.model
            let asked = calls > 0 && feed.usesEpisodeModel && target.provider != .local
                ? CallBudget.notice(episodes: calls, target: target) : "预计模型调用约 \(calls) 次"
            return "\(feed.title) · 本机 · \(items.count) 篇 · 视频缺稿 \(missing) · \(model) · \(asked) · 保存时忽略 \(skipped.count) · 恢复 \(restored.count)"
        }.joined(separator:"\n")
    }
}

extension LibraryJobs {
    func checkSubscriptions(_ feeds:[Subscription],workspace:Workspace,retry:Bool=false,
                            read:@escaping @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = FeedSource.entries) {
        guard let library=workspace.local,accepts(library.location),!feeds.isEmpty else {return}
        if !retry {resultScope="全部";presentedFeeds=feeds.map(\.id)}
        checkingBatch=feeds.count>1
        busy=true
        checksOnly=true
        total=feeds.count
        completed=0
        importSummary=""
        task=Task {
            defer {checkingBatch=false;checksPaused=false;checksOnly=false;busy=false;task=nil;currentFeed=nil;saveStatus()}
            // Most of a check is waiting for the sites, so a few are asked ahead. YouTube takes its turns at its gate
            // anyway, and a web section is read in a window.
            var ahead=[UUID:Task<[FeedParser.Entry],any Error>]()
            defer {ahead.values.forEach{$0.cancel()}}
            func answer(of feed:Subscription,at place:Int,library:LocalLibrary) async throws -> [FeedParser.Entry] {
                for next in feeds[place..<min(place+6,feeds.count)] where !next.isYouTube && next.format != "article" && ahead[next.id]==nil {
                    ahead[next.id]=Task {try await read(next,library)}
                }
                guard let task=ahead[feed.id] else {return try await read(feed,library)}
                return try await withTaskCancellationHandler {try await task.value} onCancel: {task.cancel()}
            }
            do {
                var cursor=0
                var shelved=0
                while cursor<feeds.count {
                    // Release the library lock between batches and while paused.
                    while checksPaused {try await Task.sleep(for:.milliseconds(200))}
                    try Task.checkCancellation()
                    let end=min(cursor+100,feeds.count)
                    let fd=open(library.location.folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                    guard fd>=0 else {throw LibraryIssue.changed}
                    defer {close(fd)}
                    guard flock(fd,LOCK_EX | LOCK_NB)==0 else {importSummary="资料库正在更新，请稍后重试。";return}
                    readOutcomes()
                    var fresh=try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                    var index=EpisodeIndex(fresh)
                    while cursor<end && !checksPaused {
                        let requested=feeds[cursor]
                        cursor+=1
                        guard let feed=subscriptions.first(where:{$0.id==requested.id && $0.url==requested.url}) else {continue}
                        guard service.permits(library.location),workspace.jobs === self,!Task.isCancelled else {return}
                        currentFeed=feed.id
                        do {
                            let entries:[FeedParser.Entry]
                            var incomplete:String?
                            do {entries=try await answer(of:feed,at:cursor-1,library:fresh)}
                            catch let partial as FeedSource.IncompleteArticles {
                                // What did arrive goes to the shelf too, as with the scheduled check.
                                entries=partial.entries
                                incomplete=partial.message
                            }
                            guard service.permits(library.location),workspace.jobs === self,!Task.isCancelled else {return}
                            // Its group may change meanwhile. A source that was removed keeps no result.
                            guard subscriptions.contains(where:{$0.id==feed.id && $0.url==feed.url}) else {completed+=1;continue}
                            let previous=results[feed.id] ?? []
                            let rows=try FeedResult.checking(entries,feed:feed,library:fresh,previous:previous,index:index)
                            let added=rows.pendingIDs.subtracting(previous.map(\.id)).count
                            results[feed.id]=rows
                            let shelf=await shelve(feed,entries:entries,rows:rows,previous:previous,library:fresh,index:&index,
                                authorized:{ [self] in
                                    service.permits(library.location) && workspace.jobs === self &&
                                        subscriptions.contains{$0.id==feed.id && $0.url==feed.url}
                                })
                            guard service.permits(library.location),workspace.jobs === self else {return}
                            results[feed.id]=shelf.rows
                            shelved+=shelf.stored
                            // The next source must know what this one has just saved, or one link is saved twice.
                            if shelf.stored>0 {
                                fresh=try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:fresh)
                                index=EpisodeIndex(fresh)
                            }
                            finish(feed,message:incomplete ?? "新增 \(max(added,shelf.stored)) · 收进书架 \(shelf.stored) · 待选 \(shelf.rows.pendingIDs.count) · 已收录 \(shelf.rows.savedCount)",failed:incomplete != nil)
                        } catch {
                            guard service.permits(library.location),workspace.jobs === self,!Task.isCancelled else {return}
                            finish(feed,message:"检查失败，已保留上次结果",failed:true)
                        }
                    }
                    currentFeed=nil
                }
                if shelved>0 {
                    let latest=try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                    if workspace.jobs === self,workspace.local?.location==library.location {workspace.reload(latest)}
                }
            } catch is CancellationError {importSummary="已停止，已完成的结果已保留。"}
            catch {importSummary="请重新扫描资料库。"}
        }
    }
}

extension LibraryJobs {
    func current(_ plan:SubscriptionPlan)->Bool {
        // The page may show other sources while this plan runs.
        let ids=Set(plan.feeds.map(\.id))
        return subscriptions.filter{ids.contains($0.id)}==plan.feeds && episodeTarget==plan.target &&
            (plan.dailyTarget == nil || plan.dailyTarget == target(.summary)) &&
            plan.feeds.allSatisfy{results[$0.id]==plan.rows[$0.id]}
    }

    @discardableResult func savePlan(_ plan:SubscriptionPlan,workspace:Workspace) -> Bool {
        guard workspace.jobs === self,let location=workspace.local?.location,accepts(location) else {return false}
        readOutcomes()
        guard current(plan) else {importSummary="结果已变化，请重新确认。";return false}
        let ids=Set(plan.feeds.map(\.id))
        subscriptions=subscriptions.map{ids.contains($0.id) ? plan.applying(to:$0):$0}
        for feed in subscriptions where ids.contains(feed.id) && plan.feeds.first(where:{$0.id==feed.id})?.ignored != feed.ignored {
            guard var rows=results[feed.id] else {continue}
            for i in rows.indices where rows[i].selectable && rows[i].status == .pending {
                let key=rows[i].choice(feed)
                if plan.selected.contains(key) || (plan.scope.contains(key) && rows[i].ignored==true) {rows[i].ignored=nil}
                else if plan.scope.contains(key) {rows[i].ignored=true}
            }
            results[feed.id]=rows
            updateSummary(feed)
        }
        importSummary="已保存忽略与恢复记录，尚未启动任务。"
        return true
    }
}
