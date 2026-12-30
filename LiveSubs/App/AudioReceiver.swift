import Foundation
import Network

/// Accepts the broadcast extension on loopback only.
final class AudioReceiver {
    var onConnect: () -> Void = {}
    var onAudio: (Data) -> Void = { _ in }
    var onDisconnect: () -> Void = {}

    private let q = DispatchQueue(label: "receiver")
    private var listener: NWListener?
    private var conn: NWConnection?

    func start() { q.async { self.listen() } }

    /// iOS closes listeners of suspended apps, so reopen whenever the app returns without a live stream.
    func refresh() { q.async { if self.conn == nil { self.listen() } } }

    private func listen() {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Loopback.port)!)
        guard let l = try? NWListener(using: p) else { return again() }
        listener = l
        l.stateUpdateHandler = { [weak self] st in if case .failed = st { self?.again() } }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: q)
    }

    private func again() { q.asyncAfter(deadline: .now() + 1) { if self.conn == nil { self.listen() } } }

    private func accept(_ c: NWConnection) {
        conn?.cancel()
        conn = c
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c, c === self.conn else { return }
            if case .failed = st { self.drop() }
        }
        c.start(queue: q)
        DispatchQueue.main.async { self.onConnect() }
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, eof, err in
            guard let self, c === self.conn else { return }
            if let d, !d.isEmpty { DispatchQueue.main.async { self.onAudio(d) } }
            if eof || err != nil { self.drop() } else { self.read(c) }
        }
    }

    private func drop() {
        conn?.cancel(); conn = nil
        DispatchQueue.main.async { self.onDisconnect() }
    }

    /// Tells the extension to end the screen broadcast.
    func stopBroadcast() {
        q.async {
            guard let c = self.conn else { return }
            c.send(content: Data([1]), completion: .contentProcessed { _ in
                self.q.asyncAfter(deadline: .now() + 0.3) { if c === self.conn { self.drop() } }
            })
        }
    }
}
