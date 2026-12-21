import Foundation
import SparkIngestion

// One request per process. No workspace defaults, user library or credentials.
enum EpisodeWorker {
    struct Input: Decodable {
        let version:Int
        let video:String
        let allowAudio:Bool
        let stage:String
        let transcript:String?
    }
    static func process(_ input:Input, model:String,
                        timedSubtitles:@escaping @Sendable (URL) async throws -> CaptionTimeline = OfflineCapture.timedSubtitles,
                        transcribe:(@Sendable (URL) async throws -> String)? = nil) async throws -> [String:String] {
        guard input.version==1, EpisodeIndex.video(input.video)==input.video,
              let url=URL(string:"https://www.youtube.com/watch?v="+input.video) else {throw LibraryIssue.changed}
        if input.stage=="collect" {
            let source = EpisodeCaptionSource()
            let result=try await EpisodeService.acquire(url,allowAudio:input.allowAudio,
                subtitles:{try await source.download($0,using:timedSubtitles)},transcribe:{ link in
                    if let transcribe {return try await transcribe(link)}
                    return try await YouTubeCaptions.audioTranscript(link,videoDuration:source.videoDuration)
                },progress:{_ in})
            let notes=EpisodeNotes(result.text)
            guard !notes.paragraphs.isEmpty else {throw LibraryIssue.noReadableFiles}
            let raw: EpisodeTranscript
            if let original = await source.timeline?.original {
                raw = try EpisodeTranscript(original)
            } else {
                raw = try EpisodeTranscript(text:result.text)
            }
            var output = ["source":result.source.rawValue,"transcript":notes.paragraphs.joined(separator:"\n\n"),
                    "rawTranscriptBase64":raw.asset.data.base64EncodedString(),
                    "rawTranscriptFormat":raw.asset.ext,"rawTranscriptSHA256":raw.digest,
                    "highlights":notes.highlights.joined(separator:"\n")]
            if result.source == .local_asr && transcribe == nil { output["asrVerified"] = "1" }
            return output
        }
        guard input.stage=="summarize",let text=input.transcript, !text.isEmpty else {throw LibraryIssue.changed}
        guard let summary=try await EpisodeNotes(text).localSummary(model:model) else {
            return ["error":"model_unavailable"]
        }
        return ["summary":summary]
    }

    static func run() async {
        let output:[String:String]
        do {
            let data=FileHandle.standardInput.readDataToEndOfFile()
            guard data.count<=16_777_216 else {throw LibraryIssue.changed}
            let input=try JSONDecoder().decode(Input.self,from:data)
            output=try await process(input,model:ProcessInfo.processInfo.environment["SPARK_EPISODE_MODEL"] ?? "")
        } catch is NoCaptionTracks {output=["error":"no_captions"]}
        catch let failure as LibraryWriter.Failure {
            output=["error":failure.sourceIssue?.rawValue ?? "stage_failed"]
        }
        catch is URLError {output=["error":"unavailable"]}
        catch {output=["error":"stage_failed"]}
        if let data=try? JSONEncoder().encode(output) {FileHandle.standardOutput.write(data)}
    }
}
