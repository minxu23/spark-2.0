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
    static func process(_ input:Input, model:String) async throws -> [String:String] {
        guard input.version==1, EpisodeIndex.video(input.video)==input.video,
              let url=URL(string:"https://www.youtube.com/watch?v="+input.video) else {throw LibraryIssue.changed}
        if input.stage=="collect" {
            let result=try await EpisodeService.acquire(url,allowAudio:input.allowAudio,
                subtitles:OfflineCapture.subtitles,transcribe:YouTubeCaptions.audioTranscript,progress:{_ in})
            let notes=EpisodeNotes(result.text)
            guard !notes.paragraphs.isEmpty else {throw LibraryIssue.noReadableFiles}
            return ["source":result.source.rawValue,"transcript":notes.paragraphs.joined(separator:"\n\n"),
                    "highlights":notes.highlights.joined(separator:"\n")]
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
        catch is URLError {output=["error":"unavailable"]}
        catch {output=["error":"stage_failed"]}
        if let data=try? JSONEncoder().encode(output) {FileHandle.standardOutput.write(data)}
    }
}
