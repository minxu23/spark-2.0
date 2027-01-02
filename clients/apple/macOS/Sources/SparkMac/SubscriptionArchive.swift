import Foundation
import CryptoKit
import Darwin

extension Subscription {
    var groupName:String {
        let value = (legacyGroup ?? "").components(separatedBy:.newlines).joined(separator:" ")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty ? "未分组" : value
    }

    var archiveCategory:String {
        if kind=="播客",imported==true,safeLegacyFolder?.hasPrefix("会议/")==true {return "会议"}
        return ["播客","会议"].contains(kind) ? kind : "信息"
    }

    fileprivate var safeLegacyFolder:String? {
        guard let legacyFolder else {return nil}
        let parts=legacyFolder.components(separatedBy:"/")
        guard Self.validArchiveHierarchy(parts) else {return nil}
        if parts.count>1 {
            let category=parts[0]=="信息跟进" ? "信息":parts[0]
            guard category==kind || (kind=="播客" && imported==true && category=="会议") else {return nil}
        }
        return legacyFolder
    }

    var archiveFolder:String {
        if let legacyFolder=safeLegacyFolder {
            let parts=legacyFolder.components(separatedBy:"/")
            let category=parts.first=="信息跟进" ? "信息":parts.first
            if category==archiveCategory, parts.count>=2 {
                return ([archiveCategory]+parts.dropFirst().map(LibraryWriter.sourceDirectory)).joined(separator:"/")
            }
        }
        let name=archiveName ?? title
        if archiveCategory=="会议", name.contains("/") {
            return "会议/" + (LibraryWriter.conferenceDirectory(name) ?? "未命名来源")
        }
        return archiveCategory + "/" + LibraryWriter.sourceDirectory(Self.component(name, fallback:"未命名来源", limit:120))
    }

    static func validArchiveHierarchy(_ parts:[String])->Bool {
        guard let first=parts.first else {return false}
        let categories=["信息","信息跟进","播客","会议"]
        if parts.count==1 {return !categories.contains(first) && validArchiveComponent(first)}
        return categories.contains(first) && (first=="会议" || parts.count==2)
            && parts.allSatisfy(validArchiveComponent)
    }

    static func validArchiveComponent(_ value:String)->Bool {
        let trimmed=value.trimmingCharacters(in:.whitespaces)
        return !trimmed.isEmpty && !LocalLibrary.excluded(trimmed) && value.utf8.count<=255
            && value.rangeOfCharacter(from:archiveUnsafe)==nil
    }

    private static let archiveUnsafe = CharacterSet.controlCharacters.union(.init(charactersIn:"/\\:*?\"<>|"))

    private static func component(_ input:String, fallback:String, limit:Int) -> String {
        let cleaned = input.components(separatedBy:archiveUnsafe).joined(separator:" ")
            .split(whereSeparator:\.isWhitespace).joined(separator:" ")
        let visible=String(cleaned.drop(while:{$0=="." || $0==" "}))
        let value=String(visible.unicodeScalars.prefix(limit)).trimmingCharacters(in:.whitespacesAndNewlines)
        let result=fitArchiveName(value,bytes:255)
        return result.isEmpty || LocalLibrary.excluded(result) ? fallback : result
    }

    static func fitArchiveName(_ input:String,bytes:Int)->String {
        if input.utf8.count<=bytes {return input}
        var used=0
        let prefix=input.unicodeScalars.prefix { scalar in
            used += scalar.utf8.count
            return used<=bytes
        }
        return String(prefix).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    func archivePath(_ library:LocalLibrary,title:String,published:String,identity:String,
                     now:Date=Date(),timeZone:TimeZone = .current,reserving:Set<String>=[]) -> String {
        archivePlacement(library,title:title,published:published,identity:identity,
                         now:now,timeZone:timeZone,reserving:reserving).path
    }

    func archivePlacement(_ library:LocalLibrary,title:String,published:String,identity:String,
                          now:Date=Date(),timeZone:TimeZone = .current,reserving:Set<String>=[])
        -> (path:String, existing:Bool) {
        let instant=FeedParser.Entry.publicationInstant(published)
        let localDay=(instant ?? now).formatted(
            Date.VerbatimFormatStyle(format:"\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)",
                                     locale:Locale(identifier:"en_US_POSIX"),timeZone:timeZone,
                                     calendar:Calendar(identifier:.gregorian)))
        let day=instant == nil ? FeedParser.Entry.day(published) ?? localDay : localDay
        let folder=archiveFolder
        let source=library.prefix+folder+"/"
        let isMedia=archiveCategory != "信息"
        let parent=isMedia && (safeLegacyFolder != nil || imported == true) ? source+"transcripts/":source
        let stem=LibraryWriter.datedArchiveStem(title,day:day,category:archiveCategory)
        let keys=Set(subscriptionKeys(identity).map{"spark_subscription_key: "+$0})
        let video=isYouTube ? EpisodeIndex.video(identity):nil

        if let path=flatArchivePaths(library,identity:identity).first(where:{
            !reserving.contains($0) && Self.hasFlatArchive(library,path:$0)
        }) {return (path,true)}

        // Preserve retries against the previous directory and filename rules, including stale snapshots.
        let formerName:String
        if isMedia {
            formerName=Self.component(title,fallback:"untitled",limit:80)
        } else {
            let cleaned=title.replacing(/[\\\/:*?"<>|#^\[\]\p{Cc}]+/,with:" ")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            formerName=cleaned.isEmpty ? "未命名":String(cleaned.unicodeScalars.prefix(60))
        }
        func filename(_ base:String,_ suffix:String)->String {
            Self.fitArchiveName(base,bytes:255-suffix.utf8.count)+suffix
        }
        func owns(_ dir:Int32,_ file:String)->Bool {
            var info=stat()
            guard fstatat(dir,file,&info,AT_SYMLINK_NOFOLLOW)==0,
                  info.st_mode & S_IFMT == S_IFREG,
                  let data=try? LibraryWriter.read(dir,file),
                  let text=String(data:data,encoding:.utf8) else {return false}
            return Self.ownsArchive(text,keys:keys,video:video)
        }
        var folders=[folder]
        if let legacy=safeLegacyFolder {folders.append(legacy)}
        if archiveCategory=="会议",folder.dropFirst("会议/".count).contains("/") {
            // Earlier clients flattened the meeting title or retained only the track.
            let flat=Self.component(archiveName ?? self.title,fallback:"未命名来源",limit:120)
            folders.append("会议/"+LibraryWriter.sourceDirectory(flat))
        }
        if !isMedia {folders.append("信息跟进/"+folder.dropFirst("信息/".count))}
        if archiveKinds.contains("播客"), archiveCategory=="会议" {
            let name=String(folder.split(separator:"/").last ?? "")
            folders.append("播客/"+name)
        }
        let parents=[parent]+folders.flatMap { folder in
            let path=library.prefix+folder+"/"
            return isMedia ? [path,path+"transcripts/"]:[path]
        }
        let days=Set([day,FeedParser.Entry.day(published) ?? day])
        let stems=Set(days.flatMap { date in
            [LibraryWriter.datedArchiveStem(title,day:date,category:archiveCategory),
             LibraryWriter.datedArchiveStem(title,day:date),date+"_"+formerName]
        })
        var checked=Set<String>()
        for directory in parents where checked.insert(directory).inserted {
            if let path=Self.firstArchive(in:library,parent:directory,matching:{ dir,file in
                guard file.hasSuffix(".md"), days.contains(String(file.prefix(8))),
                      !reserving.contains(directory+file) else {return false}
                return stems.contains { DistinctName.matches(file,stem:$0) } && owns(dir,file)
            }) {return (path,true)}
        }
        let dir=(try? LibraryWriter.directory(library.location,parent+"untitled.md",create:false))?.0
        defer {try? dir?.close()}
        // The refresh and collection entry points hold the library lock while choosing and writing the name.
        // A day without hours says nothing; the feed's own time of the day does.
        let time=published.contains(":") ? Article.contentDate(["published":published],"") : nil
        let names=DistinctName.candidates(stem,time:time,identity:identity)
        for file in names {
            let path=parent+file
            if reserving.contains(path) {continue}
            guard let dir else {return (path,false)}
            var info=stat()
            if fstatat(dir.fileDescriptor,file,&info,AT_SYMLINK_NOFOLLOW) != 0 {return (path,false)}
            if owns(dir.fileDescriptor,file) {return (path,true)}
        }
        // All names are taken. The caller creates exclusively, so nothing is written over.
        return (parent+names[names.count-1],false)
    }

    private static func firstArchive(in library:LocalLibrary,parent:String,
                                     matching:(Int32,String)->Bool)->String? {
        guard let (dir,_)=try? LibraryWriter.directory(library.location,parent+"untitled.md",create:false)
        else {return nil}
        defer {try? dir.close()}
        let listing=dup(dir.fileDescriptor)
        guard listing>=0 else {return nil}
        guard let stream=fdopendir(listing) else {close(listing);return nil}
        defer {closedir(stream)}
        var matches=[String]()
        while let entry=readdir(stream) {
            let file=withUnsafeBytes(of:&entry.pointee.d_name) {
                String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)
            }
            if matching(dir.fileDescriptor,file) {matches.append(file)}
        }
        return matches.min().map {parent+$0}
    }

    func flatArchivePaths(_ library:LocalLibrary,identity:String)->[String] {
        let folders=archiveKinds.flatMap { $0=="信息" ? [$0,"信息跟进"]:[$0] }
        return folders.flatMap { folder in
            archiveSources.map { source in
                Self.flatArchivePath(library,folder:folder,source:source,identity:identity)
            }
        }
    }

    fileprivate static func flatArchivePath(_ library:LocalLibrary,folder:String,source:URL,identity:String)->String {
        library.prefix+folder+"/"+LibraryWriter.hash(source.absoluteString+"\n"+identity)+".md"
    }

    private static func hasFlatArchive(_ library:LocalLibrary,path:String)->Bool {
        guard let (dir,file)=try? LibraryWriter.directory(library.location,path,create:false) else {return false}
        defer {try? dir.close()}
        var info=stat()
        return fstatat(dir.fileDescriptor,file,&info,AT_SYMLINK_NOFOLLOW)==0
            && info.st_mode & S_IFMT == S_IFREG
    }

    func subscriptionKey(_ identity:String,source:URL,kind:String?=nil)->String {
        LibraryWriter.hash([kind ?? self.kind,source.absoluteString,identity].joined(separator:"\n"))
    }

    var archiveSources:[URL] {[url]+(priorURLs ?? [])}

    var archiveKinds:[String] {
        imported==true && archiveCategory=="会议" ? [kind,kind=="会议" ? "播客":"会议"]:[kind]
    }

    func subscriptionKeys(_ identity:String)->[String] {
        archiveKinds.flatMap { kind in archiveSources.map { subscriptionKey(identity,source:$0,kind:kind) } }
    }

    static func ownsArchive(_ text:String,keys:Set<String>=[],video:String?)->Bool {
        guard text.hasPrefix("---\n"),
              let end=text.range(of:"\n---\n",range:text.index(text.startIndex,offsetBy:3)..<text.endIndex)
        else {return false}
        return text[..<end.lowerBound].split(separator:"\n").contains { line in
            keys.contains(String(line)) || video.map {line=="spark_video: "+$0}==true
        }
    }

    var groupField:String {
        guard kind=="信息",groupName != "未分组" else {return ""}
        let value=String(decoding:(try? JSONEncoder().encode(groupName)) ?? Data(),as:UTF8.self)
        return "group: "+value+"\n"
    }

    var isYouTubeChannel:Bool {
        guard isYouTube,let components=URLComponents(url:url,resolvingAgainstBaseURL:false) else {return false}
        if components.queryItems?.contains(where:{$0.name=="list" || $0.name=="playlist_id"})==true {return false}
        let path=components.path
        return path.hasPrefix("/@") || ["/channel/","/user/","/c/"].contains(where:path.hasPrefix)
            || components.queryItems?.contains(where:{$0.name=="channel_id"})==true
    }
}

extension FeedParser.Entry {
    static func publicationInstant(_ value:String)->Date? {
        guard value.contains("T") else {return nil}
        return (try? Date(value,strategy:.iso8601))
            ?? (try? Date(value,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:true)))
    }

    static func day(_ value:String)->String? {
        guard let match=value.firstMatch(of:/^([0-9]{4})[-.]?([0-9]{2})[-.]?([0-9]{2})(?![0-9])/),
              Article.contentDate(["date":value],"") != nil else {return nil}
        return "\(match.1)\(match.2)\(match.3)"
    }
    func identityHash(_ feed:Subscription)->String {
        identityHash(feed,source:feed.url)
    }
    func identityHash(_ feed:Subscription,source:URL)->String {
        feed.subscriptionKey(identity,source:source)
    }
    func identityField(_ feed:Subscription)->String {
        "spark_subscription_key: "+identityHash(feed)+"\n"
    }
    func flatPath(in library:LocalLibrary,for feed:Subscription,source:URL?=nil,kind:String?=nil)->String {
        Subscription.flatArchivePath(library,folder:kind ?? feed.kind,source:source ?? feed.url,identity:identity)
    }

    var videoID:String? {EpisodeIndex.video(link) ?? EpisodeIndex.video(key)}

    var seconds:Double? {
        let parts=duration.split(separator:":",omittingEmptySubsequences:false)
        let values=parts.compactMap {Double($0)}
        guard (1...3).contains(parts.count),parts.count==values.count,values.allSatisfy({$0.isFinite && $0>=0}) else {return nil}
        return values.reduce(0){$0*60+$1}
    }

    var isShortVideo:Bool {
        if let shortHint {return shortHint}
        guard videoID != nil else {return false}
        if URL(string:link)?.path.hasPrefix("/shorts/")==true {return true}
        return seconds.map{0 < $0 && $0 <= 180} ?? false
    }

    func ids(for feed:Subscription)->Set<String> {
        var values=Set([identity,key,link].filter{!$0.isEmpty})
        if feed.isYouTube,let id=videoID {
            values.formUnion([id,"yt:video:"+id])
        } else {
            let legacyKey=feed.format=="article" || key.isEmpty ? link:key
            if !legacyKey.isEmpty {
                let hash=Insecure.SHA1.hash(data:Data(legacyKey.utf8))
                values.insert(hash.prefix(8).map{String(format:"%02x",$0)}.joined())
            }
        }
        return values
    }

    static func newestFirst(_ entries:[Self])->[Self] {
        entries.map{(day($0.published) ?? "",$0)}.sorted{$0.0>$1.0}.map(\.1)
    }
}

/// 信息源第一次刷新只收最近十篇。保留同一日后来出现的新文章。
struct FeedBoundary:Codable,Sendable,Equatable {
    static let limit=10
    let day:String
    let skipped:Set<String>

    static func initial(_ entries:[FeedParser.Entry], now:Date=Date())->Self? {
        var seen=Set<String>()
        let dated=entries.compactMap { entry -> (String,String)? in
            guard let date=FeedParser.Entry.day(entry.published) else {return nil}
            return (date,entry.identity)
        }.sorted{$0.0>$1.0}.filter{seen.insert($0.1).inserted}
        guard let day=dated.prefix(limit).last?.0 else {return nil}
        let parts=Calendar(identifier:.gregorian).dateComponents([.year,.month,.day],from:now)
        let today=String(format:"%04d%02d%02d",parts.year ?? 1,parts.month ?? 1,parts.day ?? 1)
        let skip=dated.dropFirst(limit).filter{$0.0==day}.prefix(2000).map{$0.1}
        return Self(day:min(day,today),skipped:day>today ? []:Set(skip))
    }

    func includes(_ entry:FeedParser.Entry,feed:Subscription?=nil)->Bool {
        guard let date=FeedParser.Entry.day(entry.published) else {return true}
        let ids=feed.map{entry.ids(for:$0)} ?? Set([entry.identity])
        return date>day || (date==day && skipped.isDisjoint(with:ids))
    }
}

/// Read Spark 1.0 processing state without modifying its manifest or manuscripts.
struct SubscriptionHistory {
    struct Record {
        let id:String
        let entry:FeedParser.Entry
        let ok:Bool
        let noContent:Bool
        let waiting:Bool
        let error:String?
        let usableDate:Bool
        let updated:String
    }

    var records=[String:Record]()
    var queued=Set<String>()
    var isEmpty:Bool {records.isEmpty && queued.isEmpty}

    /// `brought` holds the lists that came with a migration, for folders that have none themselves.
    init(_ feed:Subscription,library:LocalLibrary,brought:PersonalStore = .own) {
        let name=String(feed.archiveFolder.split(separator:"/").last ?? "")
        let fallback=feed.kind=="信息" ? ["信息跟进/"+name,"信息/"+name] : [feed.archiveFolder,name]
        var seen=Set<String>()
        let folders=[feed.safeLegacyFolder,feed.archiveFolder].compactMap{$0}+fallback
        for folder in folders where seen.insert(folder).inserted {
            guard Subscription.validArchiveHierarchy(folder.components(separatedBy:"/")),
                  let data=Self.read(library,folder:folder) ?? Self.brought(brought,library.location,folder:folder),
                  let manifest=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else {continue}
            let rows=manifest["entries"] as? [String:[String:Any]] ?? [:]
            queued.formUnion(manifest["queued_ids"] as? [String] ?? [])
            queued.formUnion(queued.compactMap(EpisodeIndex.video))
            for (id,row) in rows {
                let item=row["entry"] as? [String:Any] ?? [:]
                let ok=row["ok"] as? Bool == true
                let usableDate=item["publish_guessed"] as? Bool != true
                let file=(row["relative_path"] as? String ?? "") as NSString
                let published=usableDate ? (item["publish_at"] as? String ?? item["publish_date"] as? String
                    ?? FeedParser.Entry.day(file.lastPathComponent) ?? "") : ""
                let entry=FeedParser.Entry(title:item["title"] as? String ?? "",link:item["url"] as? String ?? "",
                    key:item["id"] as? String ?? id,published:published)
                let record=Record(id:id,entry:entry,ok:ok,noContent:row["no_content"] as? Bool == true,
                    waiting:!ok && row["awaiting_transcription"] is [String:Any],error:row["error"] as? String,
                    usableDate:usableDate,updated:row["updated_at"] as? String ?? "")
                if records[id]?.ok != true {records[id]=record}
            }
        }
    }

    func matching(_ entries:[FeedParser.Entry],feed:Subscription)->[String:Record] {
        guard !records.isEmpty else {return [:]}
        var seen=Set<String>()
        let unique=entries.filter{seen.insert($0.identity).inserted}
        let ids=unique.map{$0.ids(for:feed)}
        let incoming=ids.reduce(into:Set<String>()){$0.formUnion($1)}
        let stale=records.values.filter{!incoming.contains($0.id) && !incoming.contains($0.entry.key)}
        let oldLinks=Dictionary(grouping:stale){EpisodeIndex.address($0.entry.link) ?? ""}
        let incomingLinks=Dictionary(grouping:unique){EpisodeIndex.address($0.link) ?? ""}
        let oldKeys=Dictionary(grouping:records.values,by:{ $0.entry.key })
        var result=[String:Record]()
        var used=Set<String>()
        for (entry,aliases) in zip(unique,ids) {
            if let exact=records[entry.identity] ?? Self.preferred(aliases.compactMap{records[$0]}) {
                result[entry.identity]=exact
            } else if !entry.key.isEmpty,let exact=oldKeys[entry.key],exact.count==1,let row=exact.first {
                result[entry.identity]=row
            }
        }
        if feed.isYouTube {
            let videos=Dictionary(grouping:records.values) {
                $0.entry.videoID ?? EpisodeIndex.video($0.id) ?? ""
            }
            for entry in unique {
                guard let id=entry.videoID,let candidates=videos[id] else {continue}
                result[entry.identity]=candidates.sorted {
                    if $0.ok != $1.ok {return $0.ok}
                    if $0.waiting != $1.waiting {return $0.waiting}
                    return $0.updated == $1.updated ? $0.id<$1.id : $0.updated>$1.updated
                }.first
            }
            return result
        }
        var ambiguousLinks=Set<String>()
        for entry in unique where result[entry.identity]==nil {
            guard let link=EpisodeIndex.address(entry.link) else {continue}
            let candidates=(oldLinks[link] ?? []).filter{!used.contains($0.id) && entry.compatibleDate(with:$0.entry.published)}
            if candidates.isEmpty {continue}
            if incomingLinks[link]?.count==1,let row=Self.preferred(candidates) {
                result[entry.identity]=row
                used.insert(row.id)
            } else {
                ambiguousLinks.insert(entry.identity)
            }
        }
        let oldTitles=Dictionary(grouping:stale.filter{!used.contains($0.id)}){$0.entry.migrationTitle}
        let newTitles=Dictionary(grouping:unique.filter{result[$0.identity]==nil && !ambiguousLinks.contains($0.identity)}){$0.migrationTitle}
        for (title,group) in newTitles where title.count>=6 {
            let candidates=oldTitles[title] ?? []
            guard !candidates.isEmpty else {continue}
            var choices=[String:Record]()
            for entry in group {
                if let row=Self.preferred(Self.titleMatches(entry,candidates:candidates)) {
                    choices[entry.identity]=row
                }
            }
            let claimed=Dictionary(grouping:choices.values,by:\.id)
            for (id,row) in choices where claimed[row.id]?.count==1 {
                result[id]=row
            }
        }
        return result
    }

    private static func preferred(_ rows:[Record])->Record? {
        if rows.count<=1 {return rows.first}
        let saved=rows.filter(\.ok)
        if saved.count==1 {return saved.first}
        guard saved.isEmpty,let newest=rows.max(by:{$0.updated<$1.updated}),
              !newest.updated.isEmpty,rows.filter({$0.updated==newest.updated}).count==1 else {return nil}
        return newest
    }

    private static func titleMatches(_ entry:FeedParser.Entry,candidates:[Record])->[Record] {
        guard let day=FeedParser.Entry.day(entry.published),
              let date=Article.contentDate(["date":day],"") else {
            return candidates.count==1 && entry.migrationTitle.count>=12 ? candidates:[]
        }
        let calendar=Calendar(identifier:.gregorian)
        let nearby=candidates.filter { row in
            guard let day=FeedParser.Entry.day(row.entry.published),
                  let previous=Article.contentDate(["date":day],""),
                  let days=calendar.dateComponents([.day],from:previous,to:date).day else {return false}
            return abs(days)<=1
        }
        if !nearby.isEmpty {return nearby}
        return candidates.count==1 && FeedParser.Entry.day(candidates[0].entry.published)==nil ? candidates:[]
    }

    private static func name(_ location:LibraryLocation,_ folder:String)->String {
        "history-"+LibraryWriter.hash(location.readingStorageID+"\n"+folder)+".json"
    }

    private static func brought(_ store:PersonalStore,_ location:LibraryLocation,folder:String)->Data? {
        try? Data(contentsOf:store.folder.appendingPathComponent(name(location,folder)))
    }

    /// Spark 1.0 wrote down beside its files what it had already seen of each subscription, also what had nothing to keep.
    /// The migrated library has no such lists. Without them old episodes would be offered again.
    static func bring(_ old:LibraryLocation,to new:LibraryLocation,store:PersonalStore) throws {
        let inner=old.folder.appendingPathComponent("Spark",isDirectory:true)
        let root=FileManager.default.fileExists(atPath:inner.path) ? inner:old.folder
        // A subscription of Spark 1.0 can also have a folder beside 「播客」 and the others.
        for top in try FileManager.default.contentsOfDirectory(atPath:root.path) where !LocalLibrary.excluded(top) {
            guard let files=FileManager.default.enumerator(atPath:root.appendingPathComponent(top).path) else {continue}
            for case let path as String in files where (path as NSString).lastPathComponent==".manifest.json" {
                let parts=[top]+path.split(separator:"/").dropLast().map(String.init)
                guard files.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
                      !parts.contains(where:LocalLibrary.excluded) else {continue}
                let data=try Data(contentsOf:root.appendingPathComponent(top+"/"+path))
                try store.write(data,name(new,parts.joined(separator:"/")))
            }
        }
    }

    private static func read(_ library:LocalLibrary,folder:String)->Data? {
        let parts=(library.prefix+folder).components(separatedBy:"/")
        guard parts.allSatisfy({!$0.isEmpty && !$0.contains("\0") && !LocalLibrary.excluded($0)}),
              (try? LibraryLocation(library.location.folder))==library.location else {return nil}
        let flags=O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let root=open(library.location.folder.path,flags)
        guard root>=0 else {return nil}
        var dir=FileHandle(fileDescriptor:root,closeOnDealloc:true)
        var st=stat()
        guard fstat(root,&st)==0,UInt64(st.st_ino)==library.location.inode else {return nil}
        for part in parts {
            let fd=openat(dir.fileDescriptor,part,flags)
            guard fd>=0 else {return nil}
            dir=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        }
        return try? LibraryWriter.read(dir.fileDescriptor,".manifest.json",limit:32*1024*1024)
    }
}

struct PodcastBacklog {
    // Legacy manifests can record the same release on either side of UTC midnight.
    static func earliestDay(for day:String)->String {
        let parser=DateFormatter()
        parser.locale=Locale(identifier:"en_US_POSIX")
        parser.timeZone=TimeZone(secondsFromGMT:0)
        parser.dateFormat="yyyyMMdd"
        guard let date=parser.date(from:day) else {return day}
        return parser.string(from:date.addingTimeInterval(-86400))
    }

    private let position:Int
    private let instant:Date?
    private let earliestDay:String?
    private let direction:Int

    init?(_ entries:[FeedParser.Entry],newestFirst:Bool,processed:(FeedParser.Entry)->String?) {
        let anchors=entries.enumerated().compactMap{ index,entry in
            processed(entry).map{(index:index, published:$0, day:FeedParser.Entry.day($0) ?? "")}
        }
        let dated=anchors.filter{!$0.day.isEmpty}
        if let newest=dated.max(by:{ lhs,rhs in
            if let a=FeedParser.Entry.publicationInstant(lhs.published),
               let b=FeedParser.Entry.publicationInstant(rhs.published) {return a<b}
            return lhs.day<rhs.day || (lhs.day==rhs.day && lhs.published<rhs.published)
        }),
           let oldest=dated.min(by:{$0.day<$1.day}) {
            position=newest.index
            instant=FeedParser.Entry.publicationInstant(newest.published)
            direction=oldest.day==newest.day ? (newestFirst ? -1:0) : (newest.index<oldest.index ? -1:1)
            earliestDay=Self.earliestDay(for:newest.day)
        } else if newestFirst,let anchor=anchors.first {
            position=anchor.index
            instant=nil
            earliestDay=nil
            direction = -1
        } else {return nil}
        if direction==0,entries.contains(where:{FeedParser.Entry.day($0.published)==nil && processed($0)==nil}) {return nil}
    }

    func isOlder(_ entry:FeedParser.Entry,position:Int)->Bool {
        if let instant,let date=FeedParser.Entry.publicationInstant(entry.published) {return date < instant}
        if let earliestDay,let day=FeedParser.Entry.day(entry.published) {return day < earliestDay}
        return direction<0 ? position>self.position : direction>0 && position<self.position
    }

}

extension FeedParser.Entry {
    var migrationTitle:String {
        title.lowercased().replacing(/[^\p{L}\p{N}]+/,with:"")
    }

    func compatibleDate(with other:String)->Bool {
        guard let a=Self.day(published),let b=Self.day(other) else {return true}
        return a==b
    }
}

