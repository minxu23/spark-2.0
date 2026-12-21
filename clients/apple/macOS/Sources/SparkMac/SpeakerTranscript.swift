import Foundation
import AVFoundation

enum SpeakerMode: String, CaseIterable {
    case plain = "普通转写"
    case channels = "左右声道各一人"
    case diarize = "自动区分（pyannote）"
}

struct SpeakerTranscript: Decodable {
    struct Segment: Decodable {
        let speaker: String?
        let text: String
        let start, end: Double
    }
    let text: String
    let truncated: Bool?
    let speaker_segments: [Segment]?
    let segments: [Segment]?

    static func read(_ path:URL) throws -> Self {
        let data = try JSONDecoder().decode(Self.self,from:Data(contentsOf:path))
        guard data.truncated != true else {throw LibraryWriter.Failure("转写结果不完整，请分段重试。")}
        return data
    }

    static func render(_ segments:[Segment]) throws -> String {
        var labels = [String:Int]()
        var lines = [String]()
        var last = ""
        for segment in segments.sorted(by:{$0.start < $1.start}) {
            let content = segment.text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !content.isEmpty else {continue}
            guard let speaker = segment.speaker, !speaker.isEmpty, segment.start >= 0, segment.end >= segment.start
            else {throw LibraryWriter.Failure("无法核对发言人或时间戳。")}
            if last != speaker {
                last = speaker
                if labels[speaker] == nil {labels[speaker] = labels.count+1}
                lines.append("发言人 " + String(labels[speaker] ?? 0) + "　")
            }
            lines[lines.count-1] += content + " "
        }
        guard !lines.isEmpty else {throw LibraryWriter.Failure("未检测到可区分的语音。")}
        return lines.map{$0.trimmingCharacters(in:.whitespaces)}.joined(separator:"\n\n")
    }

    static func recognition(_ segments:[Segment], unassigned:String? = nil) throws -> Transcription.Recognition {
        let turns = try render(segments)
        let text = turns + (unassigned.map { "\n\n## 未分角色原文\n\n" + $0 } ?? "")
        func stamp(_ milliseconds:Int) -> String {
            String(format:"%02d:%02d:%02d,%03d",milliseconds/3600000,milliseconds/60000%60,
                   milliseconds/1000%60,milliseconds%1000)
        }
        var cues = [String]()
        for segment in segments.sorted(by:{$0.start < $1.start}) {
            let content = segment.text.trimmingCharacters(in:.whitespacesAndNewlines)
            if content.isEmpty { continue }
            guard (0...864000).contains(segment.start), (segment.start...864000).contains(segment.end),
                  segment.end > segment.start else {
                return .init(text:text,raw:unassigned ?? turns)
            }
            let start = Int((segment.start * 1000).rounded())
            let end = Int((segment.end * 1000).rounded())
            guard end > start else {return .init(text:text,raw:unassigned ?? turns)}
            cues.append("\(cues.count+1)\n\(stamp(start)) --> \(stamp(end))\n\(content)")
        }
        return .init(text:text,raw:cues.joined(separator:"\n\n") + "\n",format:"srt")
    }

    static func recognize(_ url:URL, mode:SpeakerMode, tool:String, temp:URL, input:[String]) async throws -> String {
        try await recognizeWithSource(url,mode:mode,tool:tool,temp:temp,input:input).text
    }

    static func recognizeWithSource(_ url:URL, mode:SpeakerMode, tool:String, temp:URL, input:[String]) async throws -> Transcription.Recognition {
        let common = ["--model","Qwen/Qwen3-ASR-1.7B","--output-dir",temp.path,"--output-format","json","--no-progress"]
        if mode == .diarize {
            do {
                try await Transcription.command(tool,common+["--timestamps","--diarize",url.path],timeout:7200)
            } catch {
                try Task.checkCancellation()
                throw LibraryWriter.Failure("自动区分失败，请检查本机 pyannote、离线模型和时间对齐工具。可选择普通转写。")
            }
            let result = try read(temp.appendingPathComponent("audio.json"))
            return try recognition(result.speaker_segments ?? [],unassigned:result.text)
        }
        // Use only when each microphone has a dedicated, separate channel.
        let stereo = temp.appendingPathComponent("source.wav")
        try await Transcription.command("/opt/homebrew/bin/ffmpeg",input+["-vn","-ar","16000",stereo.path],timeout:900)
        guard try AVAudioFile(forReading:stereo).fileFormat.channelCount == 2 else {
            throw LibraryWriter.Failure("此模式要求两个独立声道。")
        }
        var turns = [Segment]()
        for channel in 0...1 {
            let name = "channel" + String(channel)
            let file = temp.appendingPathComponent(name + ".wav")
            try await Transcription.command("/opt/homebrew/bin/ffmpeg",
                ["-nostdin","-v","error","-i",stereo.path,"-af","pan=mono|c0=c"+String(channel),file.path],timeout:900)
            try await Transcription.command(tool,common+["--timestamps",file.path],timeout:7200)
            let result = try read(temp.appendingPathComponent(name+".json"))
            guard let words = result.segments, !words.isEmpty else {throw LibraryWriter.Failure("声道缺少有效时间戳。")}
            turns += words.map { Segment(speaker:name,text:$0.text,start:$0.start,end:$0.end) }
        }
        return try recognition(turns)
    }
}
