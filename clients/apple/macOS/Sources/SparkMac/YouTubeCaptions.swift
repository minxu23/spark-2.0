import enum SparkMobile.ForeignJSON
import SparkIngestion
import Foundation

enum YouTubeCaptions {
    typealias NoTracks = NoCaptionTracks

    static func failure(_ stage:String,_ message:String) -> LibraryWriter.Failure {
        let text=message.lowercased()
        // Video identifiers and URLs can themselves contain 403 or 429.
        func status(_ code: String) -> Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines) == code ||
                text.range(of: #"\b(?:http(?:/[0-9.]+)?(?: error)?|status code):?\s+"# + code + #"\b"#,
                           options:.regularExpression) != nil
        }
        if status("429") || text.contains("too many requests") {
            return .init(stage+"遇到 YouTube 限流（429），请稍后重试。", sourceIssue:.limited)
        }
        // A question about the age is about the video, not about this address.
        if (text.contains("sign in to confirm") && !text.contains("confirm your age")) || text.contains("not a bot") {
            return .init(stage+"遇到 YouTube 访问验证，请稍后重试。",sourceIssue:.access,pauseYouTube:true)
        }
        if text.contains("sign in") || text.contains("unusual traffic") || text.contains("private video") || status("403") || status("401") {
            return .init(stage+"被 YouTube 拒绝，请检查视频访问权限。", sourceIssue:.access,
                         pauseYouTube: !text.contains("private video") &&
                            (text.contains("bot") || text.contains("unusual traffic") || status("403") || status("401")))
        }
        if text.contains("requested format is not available") {
            return .init(stage+"失败，未找到兼容的媒体格式。可改为仅取字幕。")
        }
        if text.contains("ffmpeg is not installed") {
            return .init(stage+"需要 ffmpeg 合并音视频，请安装后重试。")
        }
        if text.contains("timed out") || text.contains("unable to download") || text.contains("resolve") {
            return .init(stage+"失败，请检查网络后重试。", sourceIssue:.unavailable)
        }
        return .init(stage+"失败，请检查视频是否可用及 yt-dlp 版本。")
    }

    struct Track:Equatable {
        let code:String
        let manual:Bool
        var format = "vtt"
    }
    private static func audioFormat(_ value: Any) -> Bool {
        guard let item = value as? [String: Any],
              let codec = item["acodec"] as? String,
              !["", "none", "unknown"].contains(codec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
              let raw = item["url"] as? String, !raw.contains(where: { $0.isWhitespace }),
              let url = URLComponents(string: raw),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false else { return false }
        return (1...65535).contains(url.port ?? 443)
    }

    static func select(_ data:Data) throws -> Track {
        guard let info=try? ForeignJSON.object(data) as? [String:Any],
              let manual=info["subtitles"] as? [String:Any],
              let automatic=info["automatic_captions"] as? [String:Any] else {
            throw LibraryWriter.Failure("字幕列表不完整，请重试。")
        }
        if let availability = info["availability"] as? String,
           ["private","premium_only","subscriber_only","needs_auth"].contains(availability),
           manual.isEmpty, automatic.isEmpty {
            throw LibraryWriter.Failure("字幕访问受限，请检查视频访问权限。", sourceIssue:.access)
        }
        func normalize(_ code: String) -> String {
            code.lowercased().replacingOccurrences(of: "_", with: "-")
        }
        func family(_ code: String) -> String {
            let parts = code.split(separator: "-")
            let language = parts.first.map(String.init) ?? ""
            if language == "zh" {
                return parts.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0) }
                    ? "zh-hant" : "zh-hans"
            }
            return language
        }
        let candidates=[manual,automatic].enumerated().flatMap { index, tracks in
            tracks.keys.compactMap { key -> Track? in
                guard key != "live_chat",key.wholeMatch(of:/[a-zA-Z][a-zA-Z0-9_-]{0,39}/) != nil,
                      let variants=tracks[key] as? [[String:Any]],
                      let format = ["vtt","srt"].first(where: { format in
                          variants.contains { $0["ext"] as? String == format }
                      }) else {return nil}
                return Track(code:key,manual:index==0,format:format)
            }
        }
        // YouTube marks the original among several voices. The language of the whole listing is that of the format
        // yt-dlp would download, which can be a dub.
        var spoken: [String: String] = [:]
        for case let item as [String: Any] in info["formats"] as? [Any] ?? [] {
            guard let code = (item["language"] as? String).map(normalize), item["acodec"] as? String != "none",
                  (item["language_preference"] as? NSNumber)?.doubleValue ?? 0 >= 10
                      || (item["format_note"] as? String)?.lowercased().contains("original") == true else { continue }
            if spoken[family(code)] == nil { spoken[family(code)] = code }
        }
        let marked = spoken.count == 1 ? spoken.first?.value : nil
        let reported = marked ?? (info["language"] as? String).map(normalize)
        let originalFamilies = Set(candidates.compactMap { track -> String? in
            let code = normalize(track.code)
            guard !track.manual, code.hasSuffix("-orig") else { return nil }
            return family(code)
        })
        // A manual track in the default dub's language may be an uploader translation.
        // A unique recognition family beats that hint, but never an explicit original voice.
        let defaultHasManual = candidates.contains { $0.manual && family(normalize($0.code)) == reported.map(family) }
        let inferred = originalFamilies.count == 1 ? originalFamilies.first : nil
        let source = reported.flatMap { code in
            code.wholeMatch(of: /[a-z][a-z0-9]*(?:-[a-z0-9]+)*/) != nil && code != "und" ? code : nil
        }.map { code in
            if marked == nil, defaultHasManual, let inferred, inferred != family(code) { return inferred }
            return code
        } ?? inferred
        let sourceFamily = source.map(family)
        var preferences = source.map { [$0] } ?? []
        // With no mark and no recognition at all, what an uploader wrote is mostly beside a voice that is Chinese:
        // YouTube recognizes English nearly always, and often not a Chinese talk of several hours.
        // yt-dlp lists under automatic captions also the streamed copies of what the uploader wrote. They recognize nothing.
        if source == nil, Set(automatic.keys.map(normalize)).isSubset(of: manual.keys.map(normalize)) { preferences += ["zh-hans", "zh-hant", "en"] }
        if sourceFamily != "en", !preferences.contains("en") { preferences.append("en") }
        if sourceFamily != "zh-hans", sourceFamily != "zh-hant", !preferences.contains("zh-hans") { preferences.append("zh-hans") }
        let preferredFamilies = preferences.map(family)
        let ranked = candidates.compactMap { track -> (Track, (Int, Int, Int, String))? in
            let code = normalize(track.code)
            let isOriginal = !track.manual && code.hasSuffix("-orig")
            let language = isOriginal ? String(code.dropLast("-orig".count)) : code
            let group = family(language)
            guard let priority = preferredFamilies.firstIndex(of: group) else { return nil }
            let variant = language == preferences[priority] ? 0 : 1
            // A translation that the uploader wrote comes after every track of what was said.
            // Only when the source is certain: without a mark, the language of the listing can be that of a dub.
            let translated = sourceFamily != nil && (marked != nil || originalFamilies == Set([sourceFamily].compactMap { $0 }))
                && group != sourceFamily
            if track.manual { return (track, (translated ? 3 : 0, priority, variant, track.code)) }
            if isOriginal {
                // Other -orig tracks can be recognition of dubbed audio.
                guard sourceFamily == group else { return nil }
                return (track, (1, priority, variant, track.code))
            }
            return (track, (translated ? 4 : 2, priority, variant, track.code))
        }
        if let best = ranked.min(by: { $0.1 < $1.1 }) { return best.0 }
        if manual.keys.allSatisfy({$0=="live_chat"}) && automatic.isEmpty,
           let formats=info["formats"] as? [Any],formats.contains(where: audioFormat),
           ["not_live","was_live"].contains(info["live_status"] as? String ?? ""),
           ["public","unlisted"].contains(info["availability"] as? String ?? "") {throw NoTracks()}
        throw LibraryWriter.Failure("无法确认可用字幕格式，请稍后重试。")
    }

    static func confirmedTrack(
        for url: URL,
        now: Date = Date(),
        list: () async throws -> Data,
        wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> (track: Track, info: Data) {
        let first = try await list()
        do {
            return (try select(first), first)
        } catch is NoTracks {
            try await wait(.seconds(10))
        }

        try Task.checkCancellation()
        var second = try await list()
        try Task.checkCancellation()
        // A relist may omit metadata. Never copy track lists, formats or access flags.
        if let initial=try? ForeignJSON.object(first) as? [String:Any],
           var current=try? ForeignJSON.object(second) as? [String:Any] {
            var changed=false
            if duration(second)==nil,let seconds=duration(first) {
                current["duration"]=seconds
                changed=true
            }
            for key in ["upload_date","webpage_url"] where (current[key] as? String ?? "").isEmpty {
                if let value=initial[key] as? String {
                    current[key]=value
                    changed=true
                }
            }
            if changed {second=try JSONSerialization.data(withJSONObject:current)}
        }
        do {
            return (try select(second), second)
        } catch is NoTracks {
            if captionsPending(second, url: url, now: now) {
                throw LibraryWriter.Failure("YouTube 字幕待生成，请稍后重试。", sourceIssue: .pending)
            }
            throw NoTracks(videoDuration:duration(second) ?? duration(first))
        }
    }

    static func duration(_ data:Data) -> Int? {
        guard let obj = try? ForeignJSON.object(data) as? [String:Any],
              let duration = obj["duration"] as? Double, (1...864000).contains(duration) else {return nil}
        return Int(duration.rounded())
    }

    private static func captionsPending(_ data: Data, url: URL, now: Date) -> Bool {
        guard let info = try? ForeignJSON.object(data) as? [String: Any],
              let uploaded = info["upload_date"] as? String else { return false }
        let page = (info["webpage_url"] as? String).flatMap { URL(string: $0) }
        let duration = info["duration"] as? Double ?? 0
        if url.path.hasPrefix("/shorts/") || page?.path.hasPrefix("/shorts/") == true ||
            (0 < duration && duration <= 180) { return false }

        // yt-dlp 的 upload_date 按 UTC 日历日判断。
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = calendar
        parser.timeZone = calendar.timeZone
        parser.dateFormat = "yyyyMMdd"
        guard let date = parser.date(from: uploaded), parser.string(from: date) == uploaded,
              let age = calendar.dateComponents([.day], from: date, to: calendar.startOfDay(for: now)).day
        else { return false }
        return (0...7).contains(age)
    }

    static func checked(_ cues: CaptionTimeline) throws -> CaptionTimeline {
        if cues.coverageGap {
            throw LibraryWriter.Failure("字幕只到第 \(cues.lastCueEnd ?? 0) 秒，节目共 \(cues.duration ?? 0) 秒。请稍后重新获取完整字幕。", sourceIssue:.incomplete)
        }
        return cues
    }

    static func fetch(_ url:URL,binary:String,folder:URL) async throws -> CaptionTimeline {
        let common=["--ignore-config","--no-playlist","--user-agent","Spark/1.0","--no-cache-dir","--skip-download"]
        let source=["--",url.absoluteString]
        let (track, info) = try await confirmedTrack(for: url, list: {
            try await Transcription.command(binary,common+["--dump-single-json"]+source,
                                            timeout:90,youtube:.list)
        })
        let flags=[track.manual ? "--write-subs":"--write-auto-subs","--sub-langs",track.code,
                   "--sub-format",track.format,"-o",folder.appendingPathComponent("video.%(ext)s").path]
        return try await Transcription.downloadCaptions(binary,arguments:common+flags+source,timeout:90,
                                                        folder:folder,track:track,duration:duration(info))
    }

    static func audioTranscript(_ url:URL, videoDuration:Int?) async throws -> String {
        let (binary,dir)=try OfflineCapture.videoTask(url)
        defer {try? FileManager.default.removeItem(at:dir)}
        let path=dir.appendingPathComponent("audio.%(ext)s")
        try await Transcription.command(binary,["--ignore-config","--no-playlist","--user-agent","Spark/1.0",
            "--no-cache-dir","--max-filesize","120M","-f","bestaudio[ext=m4a]/bestaudio[ext=webm]",
            "-o",path.path,"--",url.absoluteString],timeout:300,youtube:.audio)
        for ext in ["m4a","webm"] {
            let audio=dir.appendingPathComponent("audio."+ext)
            if let size=try? audio.resourceValues(forKeys:[.fileSizeKey]).fileSize,size>0,size<=125829120 {
                let result = try await Transcription.recognizeWithSource(audio,verifyCoverage:true,videoDuration:videoDuration)
                return String(decoding:result.original.data,as:UTF8.self)
            }
        }
        throw LibraryWriter.Failure("没有符合 120 MB 限制的音轨。")
    }
}
