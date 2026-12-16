import Foundation
import Darwin

enum Transcription {
    static func command(_ path:String,_ arguments:[String],timeout:TimeInterval) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.environment = ["HOME":NSHomeDirectory(),"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1",
                               "PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
        try Task.checkCancellation()
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        defer { if process.isRunning { process.terminate() } }
        while process.isRunning {
            if Date() > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for:.milliseconds(200))
        }
        guard process.terminationStatus == 0 else { throw LibraryWriter.Failure("转写失败，请检查 ffmpeg、Qwen3-ASR 本地模型及音轨。") }
    }

    static func recognize(_ url:URL) async throws -> String {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("SparkASR-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:temp) } // 仅本次生成的私有中间文件
        let audio = temp.appendingPathComponent("audio.wav")
        let tool = NSHomeDirectory() + "/.local/bin/mlx-qwen3-asr"
        try await command("/opt/homebrew/bin/ffmpeg",["-nostdin","-v","error","-protocol_whitelist","file","-format_whitelist","mov,mp4,m4a,3gp,3g2,mj2,mp3,wav,flac,ogg,aac,matroska,webm,aiff","-i",url.path,"-vn","-ar","16000","-ac","1",audio.path],timeout:900)
        try await command(tool,["--model","Qwen/Qwen3-ASR-1.7B","--output-dir",temp.path,"--output-format","txt","--no-progress",audio.path],timeout:7200)
        let text = try String(contentsOf:temp.appendingPathComponent("audio.txt"),encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw LibraryWriter.Failure("没有识别出语音。") }
        return text
    }

    static func transcribe(_ file:URL,library:LocalLibrary,asset:LibraryAsset? = nil) async throws -> Bool {
        let fileName = file.deletingPathExtension().lastPathComponent
        let path = asset?.path ?? file.path
        let attributes = try file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        let key = path + String(attributes.fileSize ?? 0) + String(attributes.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let target = library.prefix + "转写/" + LibraryWriter.hash(key) + ".md"
        if library.articles.contains(where:{ $0.originals[target] != nil }) { return false }
        let text:String
        if let asset {
            let (handle,length) = try asset.openVerified(limit:1073741824)
            defer { try? handle.close() }
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+"."+file.pathExtension)
            guard FileManager.default.createFile(atPath:copy.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw LibraryIssue.unavailable }
            defer { try? FileManager.default.removeItem(at:copy) }
            let out = try FileHandle(forWritingTo:copy)
            var remaining = length
            while remaining > 0 {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount:Int(min(1048576,remaining))),!chunk.isEmpty else { throw LibraryIssue.changed }
                try out.write(contentsOf:chunk)
                remaining -= Int64(chunk.count)
            }
            try out.close()
            text = try await recognize(copy)
        } else { text = try await recognize(file) }
        try Task.checkCancellation()
        let note = LibraryWriter.document(fileName+" · 文字记录",kind:path.contains("播客") ? "播客":"会议",source:"本机转写",body:"## 文字记录\n\n"+text)
        return try LibraryWriter.write(library.location,path:target,text:note,deduplicate:true)
    }

    static func scan(_ library:LocalLibrary) async throws -> Int {
        var added = 0, failed = 0
        for path in library.assets.keys.sorted() {
            guard let asset = library.asset(path),asset.mime.hasPrefix("audio/") || asset.mime.hasPrefix("video/") else { continue }
            try Task.checkCancellation()
            do { if try await transcribe(library.location.folder.appendingPathComponent(path),library:library,asset:asset) { added += 1 } }
            catch { try Task.checkCancellation(); failed += 1 }
        }
        if failed > 0 { throw LibraryWriter.Failure("新增 \(added) 份转写，\(failed) 份失败。请检查本机模型和音轨。") }
        return added
    }
}
