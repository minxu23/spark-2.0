import AVFoundation
import Foundation
import NaturalLanguage
#if canImport(Speech)
import Speech
#endif

/// What was said in an episode, with the second at which each part begins.
public struct Transcript: Codable, Sendable, Equatable {
    public struct Part: Codable, Sendable, Equatable {
        public let at: Double
        public let text: String
        /// As the publisher names them, or as they were guessed.
        public var speaker: String?
    }

    public enum Origin: String, Codable, Sendable {
        /// Written by the publisher, written by YouTube, or heard on this phone.
        case published, automatic, heard

        public var title: String {
            switch self {
            case .published: "发布者提供的字幕或文字稿"
            case .automatic: "YouTube 自动字幕"
            case .heard: "在这台设备上转写"
            }
        }
    }

    public var parts: [Part]
    /// Such as "en" or "zh-Hans".
    public let language: String
    public let origin: Origin
    /// What the page says about the episode, which often names the guests.
    var about = ""
    /// Of the video, when the subscription did not know them.
    var title = ""
    var seconds = 0
    var show = ""

    var paragraphs: [(Double, String)] { parts.map { ($0.at, $0.text) } }

    /// The names in the publisher's own text, if it names nearly everyone.
    var named: SpeakerLabels.Result? {
        guard parts.filter({ $0.speaker != nil }).count * 10 >= parts.count * 8, Set(parts.compactMap(\.speaker)).count > 1 else { return nil }
        return SpeakerLabels.Result(mode: "multi", speakers: parts.map { $0.speaker.map(SpeakerLabels.short) ?? SpeakerLabels.unknown })
    }

    /// The same words, without a part that is longer than a few pages. Cut after a sentence where there is one.
    func inPieces(of most: Int = 3000) -> Transcript {
        guard parts.contains(where: { $0.text.count > 2 * most }) else { return self }
        var result = self
        result.parts = parts.flatMap { part -> [Part] in
            guard part.text.count > 2 * most else { return [part] }
            var pieces = [Part](), rest = Substring(part.text)
            while !rest.isEmpty {
                let limit = rest.index(rest.startIndex, offsetBy: most, limitedBy: rest.endIndex) ?? rest.endIndex
                var end = limit
                if limit < rest.endIndex, let stop = rest[..<limit].lastIndex(where: { "。！？.!?；;\n".contains($0) }),
                   rest.distance(from: rest.startIndex, to: stop) > most / 2 { end = rest.index(after: stop) }
                let text = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { pieces.append(Part(at: part.at, text: text, speaker: part.speaker)) }
                rest = rest[end...]
            }
            return pieces
        }
        return result
    }

    // MARK: Reading captions

    struct Line {
        let at: Double
        let text: String
        var speaker: String?
        var isTurn = false

        /// A time that no episode has would not fit into a whole number later.
        init(at: Double, text: String, speaker: String? = nil, isTurn: Bool = false) {
            self.at = at.isFinite ? min(max(0, at), 359_999) : 0
            (self.text, self.speaker, self.isTurn) = (text, speaker, isTurn)
        }
    }

    private static func isChinese(_ character: Character?) -> Bool {
        guard let value = character?.unicodeScalars.first?.value else { return false }
        return (0x3000...0x303f).contains(value) || (0x3400...0x9fff).contains(value) || (0xf900...0xfaff).contains(value) || (0xff00...0xffef).contains(value)
    }

    /// Puts short lines together until a pause, another speaker, or about 480 characters.
    static func parts(_ lines: [Line]) -> [Part] {
        var parts = [Part](), text = "", start = 0.0, before: Line?
        func end() {
            if !text.isEmpty { parts.append(Part(at: start, text: text, speaker: before?.speaker)) }
            text = ""
        }
        for line in lines {
            if let before, line.isTurn || line.speaker != before.speaker || line.at - before.at > max(4, Double(before.text.count) / 4) || text.count > 480 { end() }
            if text.isEmpty { start = line.at }
            text += text.isEmpty || isChinese(text.last) && isChinese(line.text.first) ? line.text : " " + line.text
            before = line
        }
        end()
        return parts
    }

    /// "1:02:03.456", "02:03,456" or seconds.
    private static func time(_ text: Substring) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".").split(separator: ":").map { Double($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }

    /// WebVTT and SubRip. Automatic captions roll: the first line of a cue repeats the last one of the cue before.
    static func cues(_ text: String) -> [Line] {
        let rows = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var lines = [Line](), last = "", at: Double?
        for row in rows {
            if let arrow = row.range(of: "-->") { at = time(row[..<arrow.lowerBound]); continue }
            guard let start = at else { continue }
            if row.isEmpty { at = nil; continue }
            let voice = row.utf8.count > 4000 ? nil : row.firstMatch(of: /<v(?:\.[^\s<>]*)?[ \t]+([^<>\s][^<>]*)>/).map { String($0.1).trimmingCharacters(in: .whitespaces) }
            var words = FeedText.entities(String(row).replacing(/<[^<>]*>/, with: "")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let isTurn = words.hasPrefix(">>")
            if isTurn { words = String(words.drop { $0 == ">" || $0 == " " }) }
            guard !words.isEmpty, words != last else { continue }
            lines.append(Line(at: start, text: words, speaker: voice ?? (lines.last?.at == start ? lines.last?.speaker : nil), isTurn: isTurn))
            last = words
        }
        return lines
    }

    /// Files of captions often say nothing about their encoding. Nil for what is no text.
    static func decoded(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let big = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        var found: NSString?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { found = NSString(data: data, encoding: String.Encoding.utf16.rawValue) } else {
            NSString.stringEncoding(for: data, encodingOptions: [.suggestedEncodingsKey: [gb, big, String.Encoding.shiftJIS.rawValue, String.Encoding.windowsCP1252.rawValue],
                                                                .useOnlySuggestedEncodingsKey: true, .allowLossyKey: false], convertedString: &found, usedLossyConversion: nil)
        }
        // A few broken letters do no harm.
        let text = found.map { $0 as String } ?? String(decoding: data, as: UTF8.self)
        return text.unicodeScalars.reduce(0) { $0 + ($1 == "\u{FFFD}" || $1 == "\0" ? 1 : 0) } * 100 > text.unicodeScalars.count ? nil : text
    }

    /// The text that a podcast offers with its episode. Nil when it holds none.
    static func published(_ data: Data, language: String?, seconds: Int = 0) -> Transcript? {
        guard let text = decoded(data) else { return nil }
        let parts: [Part]
        if let value = try? ForeignJSON.object(Data(text.utf8)) {
            let rows = value as? [[String: Any]] ?? (value as? [String: Any])?["segments"] as? [[String: Any]] ?? []
            parts = Self.parts(rows.compactMap { row in
                guard let words = (row["body"] ?? row["text"]) as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return Line(at: ((row["startTime"] ?? row["start"]) as? NSNumber)?.doubleValue ?? 0, text: words.trimmingCharacters(in: .whitespacesAndNewlines),
                            speaker: (row["speaker"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            })
        } else if text.prefixMatch(of: /\s*(?:\{\s*"|\[\s*\{|\[\s*\[\s*[\[{"])/) != nil {
            // Broken, or nested without end. Its signs are nothing to read.
            return nil
        } else if text.contains("-->") {
            parts = Self.parts(cues(text))
        } else {
            parts = SpeechScript.splitParagraphs(FeedText.markdown(text, base: nil)).map { Part(at: 0, text: ArticleText.plain($0)) }.filter { !$0.text.isEmpty }
        }
        // A page that asks for a login is no transcript. Even a slow talk has more than one word in two seconds.
        guard parts.reduce(0, { $0 + $1.text.count }) >= max(200, seconds) else { return nil }
        return Transcript(parts: parts, language: language ?? Self.language(of: parts.prefix(40).map(\.text).joined(separator: "\n")), origin: .published)
    }

    /// Which language a text is written in. It only chooses the words of a prompt and the language to listen for.
    static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4000)))
        return recognizer.dominantLanguage?.rawValue ?? "en"
    }
}

/// Writes down on this phone what is said in an audio file. The file leaves the phone again afterwards.
public enum Listener {
    public typealias Hear = @Sendable (_ audio: URL, _ language: String, _ tell: @escaping @Sendable (String) -> Void) async throws -> [Transcript.Part]

    /// Whether this system can do it at all.
    public static var isPossible: Bool {
        #if canImport(Speech)
        if #available(iOS 26.0, macOS 26.0, *) { return SpeechTranscriber.isAvailable }
        #endif
        return false
    }

    public static let hear: Hear = { address, language, tell in
        #if canImport(Speech)
        if #available(iOS 26.0, macOS 26.0, *), SpeechTranscriber.isAvailable {
            let audio = try await load(address, tell)
            defer { try? FileManager.default.removeItem(at: audio) }
            return try await write(audio, language, tell)
        }
        #endif
        throw ModelClient.Failure("这台设备不能在本机转写：需要 iOS 26 或更新的系统，而且部分机型不支持。")
    }

    private static func load(_ address: URL, _ tell: @escaping @Sendable (String) -> Void) async throws -> URL {
        tell("正在下载音频")
        // Left behind when Spark was ended in the middle. Only one is loaded at a time.
        for old in (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("episode-") {
            try? FileManager.default.removeItem(at: old)
        }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 60
        settings.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: settings, delegate: FeedSource.Redirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        // A feed must not send Spark into the network at home.
        guard let address = FeedSource.encrypted(address) else { throw ModelClient.Failure("音频地址不对，没有下载。") }
        var request = URLRequest(url: address)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await session.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw ModelClient.Failure("音频没有下载下来，网站没有正常回应。")
        }
        // The system tells the format by the name.
        let known = ["mp3", "m4a", "aac", "wav", "mp4"], ending = address.pathExtension.lowercased()
        let type = response.mimeType ?? ""
        let place = FileManager.default.temporaryDirectory.appending(path: "episode-" + UUID().uuidString)
            .appendingPathExtension(known.contains(ending) ? ending : type.contains("mp4") || type.contains("m4a") ? "m4a" : "mp3")
        try FileManager.default.moveItem(at: file, to: place)
        return place
    }

    #if canImport(Speech)
    @available(iOS 26.0, macOS 26.0, *)
    private static func write(_ file: URL, _ language: String, _ tell: @escaping @Sendable (String) -> Void) async throws -> [Transcript.Part] {
        let wanted = Locale(identifier: ["zh": "zh-CN", "zh-Hans": "zh-CN", "zh-Hant": "zh-TW", "en": "en-US"][language] ?? language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw ModelClient.Failure("这台设备不能转写\(SpeechScript.langName(language))节目。")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            tell("正在下载转写用的语言包")
            try await request.downloadAndInstall()
        }
        tell("正在转写")
        let audio = try AVAudioFile(forReading: file)
        let length = Double(audio.length) / audio.processingFormat.sampleRate
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let lines = {
            var lines = [Transcript.Line](), told = 0
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines), at = result.range.start.seconds
                if !text.isEmpty { lines.append(.init(at: at, text: text)) }
                let share = length > 0 ? min(99, Int(at / length * 100)) : 0
                if share > told { told = share; tell("正在转写，\(share)%") }
            }
            return lines
        }()
        try await withTaskCancellationHandler {
            if let end = try await analyzer.analyzeSequence(from: audio) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
        try Task.checkCancellation()
        return Transcript.parts(try await lines)
    }
    #endif
}
