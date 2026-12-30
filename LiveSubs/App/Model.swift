import SwiftUI

@MainActor
final class Model: ObservableObject {
    @Published var state: LiveState = .idle
    @Published var receiving = false
    @Published var floating = false
    @Published var engine = SubtitleEngine()
    @Published var key = KeyStore.load()
    @AppStorage("context") var context = Model.defaultContext
    @AppStorage("scale") var scale = 1.0
    @AppStorage("original") var showOriginal = false

    static let defaultContext = "The speaker is usually a Japanese metal craftsman (brand: Fine Bliss Factory) chatting on a TikTok live while cutting old coins into pendants with a jeweler's saw. He thanks viewers by name for gifts. Translate into natural, everyday spoken Israeli Hebrew. Use what was said before to fill in omitted subjects. Translate the meaning, not word by word, and drop filler words. Glossary: 彫金 = צורפות, 糸鋸 = מסור צורפים, 古銭 = מטבעות עתיקים, スラブ = קופסת דירוג למטבעות, ナヴェ or ナベ = נווה, a silversmith who watches him."

    let window = FloatingWindow()
    private let gemini = GeminiLive()
    private let receiver = AudioReceiver()
    private var heard = ""
    private var started = false

    func boot() {
        guard !started else { return receiver.refresh() }
        started = true
        window.onChange = { [weak self] in self?.floating = $0 }
        gemini.onState = { [weak self] s in
            if s != .live { self?.engine.flush() }     // a new session starts a new line
            self?.state = s; self?.render()
        }
        gemini.onEvent = { [weak self] e in self?.handle(e) }
        receiver.onConnect = { [weak self] in self?.streamStarted() }
        receiver.onAudio = { [weak self] d in self?.gemini.feed(d) }
        receiver.onDisconnect = { [weak self] in self?.streamEnded() }
        receiver.start()
        window.begin()
        render()
    }

    func saveKey(_ k: String) -> Bool {
        let t = k.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeyStore.save(t) else { return false }
        key = t
        return true
    }

    private func streamStarted() {
        receiving = true
        window.begin()
        window.open()
        guard !key.isEmpty else { state = .failed("חסר מפתח של גוגל. הוסף אותו בהגדרות."); return render() }
        gemini.start(key: key, context: context)
    }

    private func streamEnded() {
        receiving = false
        gemini.stop()
        engine.flush()
        heard = ""
        if case .failed = state {} else { state = .idle }
        render()
    }

    func stop() { receiver.stopBroadcast() }

    private func handle(_ e: ServerEvent) {
        if !e.heard.isEmpty { heard = String((heard + e.heard).suffix(60)) }
        if !e.translated.isEmpty { engine.append(e.translated) }
        if e.turnEnded { engine.endTurn() }
        if !e.translated.isEmpty || (showOriginal && !e.heard.isEmpty) { render() }
    }

    func render() {
        let s = engine.shown
        var c = FloatingWindow.Content(previous: s.previous, now: s.now, scale: scale)
        switch state {
        case .waiting(let m), .failed(let m): c.note = m
        case .connecting: c.note = "מתחבר..."
        case .idle: if !receiving { c = .init(note: "מוכן. לחץ על התחל לתרגם.", scale: scale) }
        case .live: break
        }
        if showOriginal { c.heard = heard }
        window.show(c)
    }

    var status: String {
        if !receiving { if case .failed(let m) = state { return m }; return "לא פעיל" }
        switch state {
        case .live: return "מתרגם עכשיו"
        case .connecting, .idle: return "מתחבר..."
        case .waiting(let m), .failed(let m): return m
        }
    }

    var transcript: String { (engine.lines + [SubtitleEngine.clean(engine.current)]).filter { !$0.isEmpty }.joined(separator: "\n") }
}
