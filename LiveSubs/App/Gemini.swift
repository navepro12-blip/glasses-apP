import Foundation

enum LiveState: Equatable {
    case idle, connecting, live, waiting(String), failed(String)
}

/// What the server said, parsed without any networking so it can be tested.
struct ServerEvent: Equatable {
    var ready = false, turnEnded = false, goAway = false
    var heard = "", translated = ""

    static func parse(_ data: Data) -> ServerEvent {
        var e = ServerEvent()
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return e }
        e.ready = o["setupComplete"] != nil
        e.goAway = o["goAway"] != nil
        if let c = o["serverContent"] as? [String: Any] {
            e.heard = (c["inputTranscription"] as? [String: Any])?["text"] as? String ?? ""
            e.translated = (c["outputTranscription"] as? [String: Any])?["text"] as? String ?? ""
            e.turnEnded = c["turnComplete"] as? Bool == true || c["generationComplete"] as? Bool == true
        }
        return e
    }
}

enum Setup {
    static let model = "models/gemini-4-live-translate"
    static let variants = 3

    /// Variant 0 is the documented layout. The others drop the optional parts if the server rejects it.
    static func message(context: String, target: String, variant: Int) -> [String: Any] {
        var gen: [String: Any] = ["responseModalities": ["AUDIO"],
                                  "translationConfig": ["targetLanguageCode": target, "echoTargetLanguage": false]]
        var setup: [String: Any] = ["model": model]
        if variant < 2 {
            setup["inputAudioTranscription"] = [String: Any]()
            setup["outputAudioTranscription"] = [String: Any]()
        } else {
            gen["inputAudioTranscription"] = [String: Any]()
            gen["outputAudioTranscription"] = [String: Any]()
        }
        if variant == 0, !context.isEmpty { setup["systemInstruction"] = ["parts": [["text": context]]] }
        setup["generationConfig"] = gen
        return ["setup": setup]
    }
}

enum Failure: Equatable {
    case badKey, quota, badSetup(String), network

    static func classify(code: Int, reason: String, wasReady: Bool) -> Failure {
        let r = reason.lowercased()
        if r.contains("api key") || r.contains("api_key") || r.contains("unauthenticated") || r.contains("permission") { return .badKey }
        if r.contains("quota") || r.contains("exhausted") || r.contains("rate limit") || r.contains("billing") { return .quota }
        if !wasReady, code == 1007 || code == 1008 || code == 1003 { return .badSetup(reason) }
        return .network
    }
}

@MainActor
final class GeminiLive {
    var onState: (LiveState) -> Void = { _ in }
    var onEvent: (ServerEvent) -> Void = { _ in }

    private var loop: Task<Void, Never>?
    private var ws: URLSessionWebSocketTask?
    private var ready = false
    private var buffer = Data()
    private let session = URLSession(configuration: .ephemeral)
    private static let chunk = 3200            // 100 ms
    private static let maxBacklog = 160_000    // 5 s kept while reconnecting

    static func url(key: String) -> URL? {
        #if DEBUG
        if let o = ProcessInfo.processInfo.environment["LIVESUBS_URL"] { return URL(string: o) }
        #endif
        var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        c?.queryItems = [URLQueryItem(name: "key", value: key)]
        return c?.url
    }

    func start(key: String, context: String, target: String = "he") {
        stop()
        guard let url = Self.url(key: key) else { return onState(.failed("המפתח לא תקין.")) }
        loop = Task { [weak self] in
            var variant = 0, tries = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.onState(tries == 0 ? .connecting : .waiting("מתחבר מחדש..."))
                let end = await self.runOnce(url, Setup.message(context: context, target: target, variant: variant))
                if Task.isCancelled { return }
                if end.wasReady { tries = 0 }
                switch end.failure {
                case nil: continue                 // planned hand-over
                case .badKey: return self.onState(.failed("המפתח של גוגל לא תקין. בדוק אותו בהגדרות."))
                case .badSetup(let why):
                    variant += 1
                    if variant >= Setup.variants { return self.onState(.failed("גוגל דחתה את החיבור: \(why)")) }
                case .quota:
                    self.onState(.waiting("נגמרה המכסה החינמית כרגע. מנסה שוב בעוד דקה."))
                    try? await Task.sleep(for: .seconds(60))
                case .network:
                    tries += 1
                    self.onState(.waiting("אין חיבור. מנסה שוב..."))
                    try? await Task.sleep(for: .seconds(min(15, pow(2, Double(min(tries, 4))) / 2)))
                }
            }
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        ws?.cancel(with: .normalClosure, reason: nil); ws = nil
        ready = false
        buffer.removeAll()
    }

    func feed(_ pcm: Data) {
        guard loop != nil else { return }
        buffer.append(pcm)
        if !ready, buffer.count > Self.maxBacklog { buffer = Data(buffer.suffix(Self.maxBacklog)) }
        pump()
    }

    private func pump() {
        guard ready, let ws else { return }
        while buffer.count >= Self.chunk {
            let part = Data(buffer.prefix(Self.chunk))
            buffer = Data(buffer.dropFirst(Self.chunk))
            let m = #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""# + part.base64EncodedString() + #""}}}"#
            ws.send(.string(m)) { _ in }
        }
    }

    private func runOnce(_ url: URL, _ setup: [String: Any]) async -> (failure: Failure?, wasReady: Bool) {
        ready = false
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 16 << 20
        ws = t
        t.resume()
        var wasReady = false
        // Unblocks a handshake that hangs, then keeps the connection honest with pings.
        let guardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if Task.isCancelled { return }
            if self?.ready != true { t.cancel(with: .goingAway, reason: nil); return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { return }
                t.sendPing { err in if err != nil { t.cancel(with: .goingAway, reason: nil) } }
            }
        }
        defer { guardTask.cancel(); ready = false; t.cancel(with: .normalClosure, reason: nil) }
        do {
            let body = try JSONSerialization.data(withJSONObject: setup)
            try await t.send(.string(String(decoding: body, as: UTF8.self)))
            while !Task.isCancelled {
                let msg = try await t.receive()
                let data: Data
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: continue
                }
                let e = ServerEvent.parse(data)
                if e.ready { ready = true; wasReady = true; onState(.live); pump() }
                onEvent(e)
                if e.goAway { return (nil, wasReady) }
            }
            return (nil, wasReady)
        } catch {
            let reason = t.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let http = (t.response as? HTTPURLResponse)?.statusCode ?? 0
            if http == 401 || http == 403 { return (.badKey, wasReady) }
            if http == 429 { return (.quota, wasReady) }
            return (Failure.classify(code: t.closeCode.rawValue, reason: reason, wasReady: wasReady), wasReady)
        }
    }
}
