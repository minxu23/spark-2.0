import enum SparkMobile.ForeignJSON
import CoreFoundation
import Foundation

private enum EpisodePlaybackAction: String {
    case state, toggle, seek, cycleRate, pause
}

private struct EpisodePlaybackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func episodePlayback(event: [String: Any], article: Article, library: LocalLibrary,
                     workspace: Workspace) throws -> [String: Any] {
    guard article.kind == "播客",
          let name = event["action"] as? String,
          let action = EpisodePlaybackAction(rawValue: name) else {
        throw EpisodePlaybackError(message: "播放操作无效。")
    }
    let audio = workspace.catalog.audio
    guard article.track(library) != nil else {
        return ["available": false, "playing": false, "position": 0.0, "duration": 0.0,
                "rate": Double(audio.playbackRate(for:article.id))]
    }

    func positiveSeconds(_ time: Double) -> Double {
        time.isFinite && time > 0 ? time : 0
    }
    func duration() -> Double {
        let measured = audio.active == article.id ? positiveSeconds(audio.duration) : 0
        return measured > 0 ? measured : positiveSeconds(Double(article.meta.seconds))
    }

    switch action {
    case .state:
        break
    case .pause:
        if audio.active == article.id && audio.playing,
           event["playbackID"] as? String == audio.playbackID.uuidString {
            audio.toggle(article, library:library)
        }
    case .toggle:
        audio.toggle(article, library: library)
        if let failure = audio.failure { throw EpisodePlaybackError(message: failure) }
    case .seek:
        let total = duration()
        guard let value = event["seconds"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue >= 0, total > 0 else {
            throw EpisodePlaybackError(message: "收听位置无效。")
        }
        audio.seek(article, to: min(value.doubleValue, total), duration: total)
    case .cycleRate:
        audio.cyclePlaybackRate(for:article.id)
    }

    let total = duration()
    let elapsed = positiveSeconds(audio.elapsed(article))
    return ["available": true, "playbackID": audio.playbackID.uuidString, "playing": audio.active == article.id && audio.playing,
            "position": total > 0 ? min(elapsed, total) : elapsed, "duration": total,
            "rate": Double(audio.playbackRate(for:article.id))]
}

extension Article {
    func episodeList(_ key: String) -> [String] {
        guard let path = (documents.first { $0.tab == "note" } ?? documents.first)?.path,
              let text = originals[path], text.hasPrefix("---\n"),
              let end = text.range(of: "\n---\n") else { return [] }
        let prefix = key + ": "
        let rows = text[..<end.lowerBound].split(separator: "\n").filter { $0.hasPrefix(prefix) }
        guard rows.count == 1, let row = rows.first,
              let values = try? JSONDecoder().decode([String].self, from: Data(row.dropFirst(prefix.count).utf8))
        else { return [] }
        return values.filter { !$0.isEmpty }
    }

    var readerChapterTimes: [Int]? {
        guard documents.count == 1, let path = documents.first?.path,
              let text = originals[path], text.hasPrefix("---\n"),
              let end = text.range(of:"\n---\n") else { return nil }
        let prefix = "spark_chapter_times: "
        let rows = text[..<end.lowerBound].split(separator:"\n").filter { $0.hasPrefix(prefix) }
        guard rows.count == 1, let row = rows.first,
              let times = try? JSONDecoder().decode([Int].self, from:Data(row.dropFirst(prefix.count).utf8)),
              times.allSatisfy({ (0...864000).contains($0) }),
              zip(times,times.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else { return nil }
        return times
    }

    var readerChapterLabels: [Any]? {
        guard let path = (documents.first { $0.tab == "note" } ?? documents.first)?.path,
              let original = originals[path] else { return nil }
        let text = original.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n") else { return nil }
        let prefix = "spark_chapter_labels:"
        let rows = text[..<end.lowerBound].split(separator: "\n").filter { $0.hasPrefix(prefix) }
        guard rows.count == 1, let row = rows.first else { return nil }
        return (try? ForeignJSON.object(Data(row.dropFirst(prefix.count).utf8))) as? [Any]
    }
}
