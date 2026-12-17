import SparkIngestion
import Foundation

enum YouTubeCaptions {
    typealias NoTracks = NoCaptionTracks

    static func failure(_ stage:String,_ message:String) -> LibraryWriter.Failure {
        let text=message.lowercased()
        if text.contains("429") || text.contains("too many requests") {
            return .init(stage+"遇到 YouTube 限流（429），请稍后重试。")
        }
        if text.contains("sign in") || text.contains("private video") || text.contains("403") {
            return .init(stage+"被 YouTube 拒绝，请检查视频访问权限。")
        }
        if text.contains("requested format is not available") {
            return .init(stage+"失败，未找到兼容的媒体格式。可改为仅取字幕。")
        }
        if text.contains("ffmpeg is not installed") {
            return .init(stage+"需要 ffmpeg 合并音视频，请安装后重试。")
        }
        if text.contains("timed out") || text.contains("unable to download") || text.contains("resolve") {
            return .init(stage+"失败，请检查网络后重试。")
        }
        return .init(stage+"失败，请检查视频是否可用及 yt-dlp 版本。")
    }

    struct Track:Equatable {
        let code:String
        let manual:Bool
    }
    static func select(_ data:Data) throws -> Track {
        guard let info=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let manual=info["subtitles"] as? [String:Any],
              let automatic=info["automatic_captions"] as? [String:Any] else {
            throw LibraryWriter.Failure("字幕列表不完整，请重试。")
        }
        let original=(info["language"] as? String)?.split(separator:"-").first.map(String.init)
        func score(_ code:String)->Int {
            let base=String(code.split(separator:"-").first ?? "")
            if base==original {return 0}
            if base=="en" {return 1}
            if base=="zh" {return 2}
            return 3
        }
        let candidates=[manual,automatic].enumerated().flatMap { index, tracks in
            tracks.keys.compactMap { key -> Track? in
                guard key != "live_chat",key.wholeMatch(of:/[a-zA-Z][a-zA-Z0-9_-]{0,39}/) != nil,
                      let variants=tracks[key] as? [[String:Any]],
                      variants.contains(where:{$0["ext"] as? String == "vtt"}) else {return nil}
                return Track(code:key,manual:index==0)
            }
        }
        if let best=candidates.min(by:{ lhs,rhs in
            func rank(_ t:Track)->(Int,Int,Int,String) {
                let lang=score(t.code)
                return (lang==3 ? 1:0,t.manual ? 0:t.code.hasSuffix("-orig") ? 1:2,lang,t.code)
            }
            return rank(lhs)<rank(rhs)
        }) {return best}
        if manual.keys.allSatisfy({$0=="live_chat"}) && automatic.isEmpty,
           let formats=info["formats"] as? [Any],!formats.isEmpty,
           ["not_live","was_live"].contains(info["live_status"] as? String ?? ""),
           info["availability"] as? String == "public" {throw NoTracks()}
        throw LibraryWriter.Failure("无法确认可用字幕格式，请稍后重试。")
    }

    static func fetch(_ url:URL,binary:String,folder:URL) async throws -> String {
        let common=["--ignore-config","--no-playlist","--user-agent","Spark/1.0","--no-cache-dir","--skip-download","--retries","1"]
        let source=["--",url.absoluteString]
        let info=try await Transcription.command(binary,common+["--dump-single-json"]+source,
                                                  timeout:90,youtube:"读取字幕列表",capture:true)
        let track=try select(info)
        let flags=[track.manual ? "--write-subs":"--write-auto-subs","--sub-langs",track.code,
                   "--sub-format","vtt","-o",folder.appendingPathComponent("video.%(ext)s").path]
        try await Transcription.command(binary,common+flags+source,timeout:90,youtube:"下载字幕")
        return try OfflineCapture.readCaptions(in:folder,languages:[track.code])
    }

    static func audioTranscript(_ url:URL) async throws -> String {
        let (binary,dir)=try OfflineCapture.videoTask(url)
        defer {try? FileManager.default.removeItem(at:dir)}
        let path=dir.appendingPathComponent("audio.%(ext)s")
        try await Transcription.command(binary,["--ignore-config","--no-playlist","--user-agent","Spark/1.0",
            "--no-cache-dir","--max-filesize","120M","-f","bestaudio[ext=m4a]/bestaudio[ext=webm]",
            "-o",path.path,"--",url.absoluteString],timeout:300,youtube:"下载音轨")
        for ext in ["m4a","webm"] {
            let audio=dir.appendingPathComponent("audio."+ext)
            if let size=try? audio.resourceValues(forKeys:[.fileSizeKey]).fileSize,size>0,size<=125829120 {
                return try await Transcription.recognize(audio)
            }
        }
        throw LibraryWriter.Failure("没有符合 120 MB 限制的音轨。")
    }
}
