import Foundation

/// The captions of a YouTube video, after Spark 1.0 (`Captions.swift` and `YouTubeAccess.swift`, 547c105).
struct Captions: Sendable {
    /// YouTube asks for a sign-in, which this phone does not have. The video itself is fine, so it can be tried again later.
    struct Blocked: LocalizedError {
        /// Too many requests, not a check for a person.
        var isLimited = false
        var errorDescription: String? { isLimited ? "YouTube 暂时限流，没有打开这个视频。" : "YouTube 暂时要求登录验证，没有打开这个视频。" }
    }

    /// The programs that YouTube answers with captions, as yt-dlp names them.
    private struct Client: @unchecked Sendable {
        let context: [String: Any]
        let number: Int
        let agent: String
    }

    private static let clients = [
        Client(context: ["clientName": "IOS", "clientVersion": "21.26.4", "deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone",
                         "osVersion": "18.3.2.22D82"], number: 5, agent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"),
        Client(context: ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS",
                         "osVersion": "26.5.23O471"], number: 101,
               agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"),
        Client(context: ["clientName": "ANDROID_VR", "clientVersion": "1.65.10", "deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32,
                         "osName": "Android", "osVersion": "12L"], number: 28,
               agent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip")
    ]

    struct Track: Equatable { let address, language: String; let isAutomatic: Bool }

    let load: Subscriptions.Load

    /// What YouTube says about the video, with its captions if it has some.
    func read(_ video: String) async throws -> (words: Transcript, hasCaptions: Bool) {
        do { return try await look(video) } catch let refused as FeedSource.Refused where refused.status == 429 { throw Blocked(isLimited: true) }
    }

    private func look(_ video: String) async throws -> (words: Transcript, hasCaptions: Bool) {
        var isBlocked = false
        for (place, client) in Self.clients.enumerated() {
            let answer: [String: Any]
            do { answer = try await ask(video, client) } catch {
                // Without a network the others would not get through either.
                if !isBlocked { throw error }
                continue
            }
            let status = answer["playabilityStatus"] as? [String: Any], state = status?["status"] as? String, reason = status?["reason"] as? String ?? ""
            guard state == "OK" else {
                if Self.asksForSignIn(state, reason) || isBlocked { isBlocked = true; continue }
                throw ModelClient.Failure("这个视频打不开。" + (reason.isEmpty ? "" : "YouTube 的原话：" + reason.prefix(200)))
            }
            let details = answer["videoDetails"] as? [String: Any]
            let list = (answer["captions"] as? [String: Any])?["playerCaptionsTracklistRenderer"] as? [String: Any]
            let track = Self.choose((list?["captionTracks"] as? [[String: Any]] ?? []).compactMap {
                guard let address = $0["baseUrl"] as? String, let language = $0["languageCode"] as? String else { return nil }
                return Track(address: address, language: language, isAutomatic: $0["kind"] as? String == "asr")
            }, spoken: Self.spoken(answer))
            // A client that stands in may only not show them.
            if track == nil, place > 0 { continue }
            var parts = [Transcript.Part]()
            if let track {
                guard let url = URL(string: track.address + "&fmt=vtt") else { throw ModelClient.Failure("字幕地址不对。") }
                var request = URLRequest(url: url)
                request.setValue(client.agent, forHTTPHeaderField: "User-Agent")
                parts = Transcript.parts(Transcript.cues(String(decoding: try await load(request).data, as: UTF8.self)))
            }
            let result = Transcript(parts: parts, language: track?.language ?? "", origin: track?.isAutomatic == false ? .published : .automatic,
                                    about: String((details?["shortDescription"] as? String ?? "").prefix(3000)), title: details?["title"] as? String ?? "",
                                    seconds: Int(details?["lengthSeconds"] as? String ?? "") ?? 0, show: details?["author"] as? String ?? "")
            return (result, !parts.isEmpty)
        }
        throw Blocked()
    }

    private func ask(_ video: String, _ client: Client) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.agent, forHTTPHeaderField: "User-Agent")
        request.setValue(String(client.number), forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.context["clientVersion"] as? String, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["videoId": video, "context": ["client": client.context]] as [String: Any])
        guard let value = try ForeignJSON.object(try await load(request).data) as? [String: Any] else { throw ModelClient.Failure("YouTube 没有回应。") }
        return value
    }

    static func asksForSignIn(_ state: String?, _ reason: String) -> Bool {
        let reason = reason.lowercased()
        // A question about the age is about this video, not about this device.
        if reason.contains("your age") { return false }
        return reason.contains("not a bot") || reason.contains("sign in to confirm") || state == "LOGIN_REQUIRED" && (reason.contains("sign in") || reason.contains("bot"))
    }

    /// The language of the voice that YouTube marks as the original one among several.
    static func spoken(_ answer: [String: Any]) -> String? {
        let formats = (answer["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]] ?? []
        let marked = formats.compactMap { format -> String? in
            guard let track = format["audioTrack"] as? [String: Any], let id = track["id"] as? String,
                  (track["displayName"] as? String)?.lowercased().contains("original") == true || id.hasSuffix(".4") else { return nil }
            return String(id.prefix { $0 != "." })
        }
        return Set(marked.map(family)).count == 1 ? marked.first : nil
    }

    private static func family(_ code: String) -> String {
        let parts = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard parts.first == "zh" else { return parts.first ?? "" }
        return parts.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0) } ? "zh-hant" : "zh-hans"
    }

    /// What was said comes first, as on the server and the Mac: the publisher's captions in the language of the voice,
    /// then the automatic ones in it, and only then translations. Where that language is not certain,
    /// English or Chinese of the publisher, then the automatic ones, then whatever there is.
    /// A dubbed video has automatic captions for every voice, and the first may be any language.
    /// With no mark and no recognition at all, what a publisher wrote is mostly beside a voice that is Chinese:
    /// YouTube recognizes English nearly always, and often not a Chinese talk of several hours.
    static func choose(_ tracks: [Track], spoken: String? = nil) -> Track? {
        let chinese = ["zh-Hans", "zh-CN", "zh", "zh-Hant", "zh-TW"]
        let order = spoken == nil && tracks.allSatisfy { !$0.isAutomatic } ? chinese + ["en"] : ["en"] + chinese
        func preferred(_ tracks: [Track]) -> Track? {
            order.lazy.compactMap { name in tracks.first { $0.language == name || $0.language.hasPrefix(name + "-") } }.first
        }
        let own = tracks.filter { !$0.isAutomatic }, automatic = tracks.filter(\.isAutomatic)
        // Without a mark, automatic captions that are all of one language tell of it.
        let heard = Set(automatic.map { family($0.language) })
        if let source = spoken.map(family) ?? (heard.count == 1 ? heard.first : nil) {
            func original(_ tracks: [Track]) -> Track? { tracks.first { $0.language == spoken } ?? tracks.first { family($0.language) == source } }
            if let track = original(own) ?? original(automatic) { return track }
        }
        return preferred(own) ?? preferred(automatic) ?? automatic.first ?? own.first
    }
}
