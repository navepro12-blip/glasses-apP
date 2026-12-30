import CoreMedia
import Network
import ReplayKit

/// Receives the sound of whatever app is playing and forwards it to the main app. Screen frames are ignored.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "audio")
    private var down = Downsampler()
    private var link: AudioLink?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let l = AudioLink { [weak self] reason in
            self?.finishBroadcastWithError(NSError(domain: "LiveSubs", code: 1,
                                                   userInfo: [NSLocalizedFailureReasonErrorKey: reason]))
        }
        link = l
        l.start()
    }

    override func broadcastFinished() { link?.close() }

    override func processSampleBuffer(_ sb: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .audioApp, CMSampleBufferDataIsReady(sb),
              let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: &size, bufferListOut: nil,
            bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard size > 0 else { return }
        let mem = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { mem.deallocate() }
        let abl = mem.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: nil, bufferListOut: abl,
            bufferListSize: size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block) == noErr else { return }
        let mono = PCM.mono(UnsafeMutableAudioBufferListPointer(abl), asbd)
        queue.async { [self] in
            let data = down.push(mono, rate: asbd.mSampleRate)
            if !data.isEmpty { link?.send(data) }
        }
    }
}

/// TCP client to the app. Any byte or EOF coming back means "stop".
final class AudioLink {
    private let q = DispatchQueue(label: "link")
    private var conn: NWConnection?
    private var ready = false, closed = false, tries = 0, inFlight = 0
    private let onEnd: (String) -> Void

    init(onEnd: @escaping (String) -> Void) { self.onEnd = onEnd }

    func start() { q.async { self.connect() } }

    private func connect() {
        guard !closed else { return }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Loopback.port)!, using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c, c === self.conn else { return }
            switch st {
            case .ready:
                self.ready = true
                self.tries = 0
                self.listen(c)
            case .failed, .waiting: self.retry()
            default: break
            }
        }
        c.start(queue: q)
    }

    private func retry() {
        conn?.cancel(); conn = nil; ready = false; inFlight = 0
        tries += 1
        guard tries < 20 else { return finish("פתח קודם את גשר חי ואז התחל שוב.") }
        q.asyncAfter(deadline: .now() + 0.5) { self.connect() }
    }

    private func listen(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16) { [weak self] data, _, eof, err in
            guard let self, c === self.conn else { return }
            if data?.isEmpty == false || eof { self.finish("התרגום נעצר.") } else if err != nil { self.retry() }
        }
    }

    func send(_ d: Data) {
        q.async {
            // Never let audio pile up: the extension is killed above 50 MB.
            guard self.ready, self.inFlight < 160_000, let c = self.conn else { return }
            self.inFlight += d.count
            c.send(content: d, completion: .contentProcessed { [weak self] _ in self?.inFlight -= d.count })
        }
    }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true
        conn?.cancel()
        onEnd(why)
    }

    func close() { q.async { self.closed = true; self.conn?.cancel() } }
}
