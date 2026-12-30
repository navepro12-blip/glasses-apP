import AVKit
import UIKit

/// Draws subtitles into video frames and shows them in Picture in Picture, above any other app.
@MainActor
final class FloatingWindow: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    struct Content: Equatable { var previous = "", now = "", note = "", heard = "", scale: CGFloat = 1 }

    let layer = AVSampleBufferDisplayLayer()
    private(set) var isOpen = false
    var onChange: (Bool) -> Void = { _ in }
    private var pip: AVPictureInPictureController?
    private var beat: Timer?
    private var content = Content()
    private var wantsOpen = false
    private var watch: NSKeyValueObservation?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    nonisolated static let size = CGSize(width: 1080, height: 420)

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        let n = NotificationCenter.default
        n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.keepAlive() }
        }
        n.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.keepAlive() }
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let c = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.requiresLinearPlayback = true
        pip = c
        watch = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.tryOpen() }
        }
    }

    /// Silent, mixable playback: keeps us running in the background without pausing the live.
    func begin() {
        if player.engine == nil {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        }
        beat?.invalidate()
        beat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.keepAlive(); self?.draw() }
        }
        keepAlive()
        draw()
    }

    private func keepAlive() {
        guard beat != nil, !(engine.isRunning && player.isPlaying) else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
        engine.prepare()
        guard (try? engine.start()) != nil,
              let f = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 44_100) else { return }
        b.frameLength = 44_100
        player.stop()
        player.scheduleBuffer(b, at: nil, options: .loops)
        player.play()
    }

    func open() { wantsOpen = true; tryOpen() }

    private func tryOpen() {
        guard wantsOpen, let pip, pip.isPictureInPicturePossible, !pip.isPictureInPictureActive else { return }
        pip.startPictureInPicture()
    }

    func show(_ c: Content) {
        guard c != content else { return }
        content = c
        draw()
    }

    private func draw() {
        guard let sb = Self.frame(content) else { return }
        let r = layer.sampleBufferRenderer
        if r.status == .failed || r.requiresFlushToResumeDecoding { r.flush() }
        r.enqueue(sb)
    }

    // MARK: Drawing (CPU only: allowed in the background)

    static func paint(_ c: Content, in ctx: CGContext) {
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        UIColor(red: 0.04, green: 0.06, blue: 0.14, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let box = CGRect(origin: .zero, size: size).insetBy(dx: 44, dy: 30)
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        func text(_ s: String, _ pt: CGFloat, _ color: UIColor, bold: Bool = true, rtl: Bool = true) -> NSAttributedString {
            let p = NSMutableParagraphStyle()
            p.alignment = rtl ? .right : .left
            p.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
            p.lineBreakMode = .byWordWrapping
            return NSAttributedString(string: s, attributes: [.font: UIFont.systemFont(ofSize: pt, weight: bold ? .semibold : .regular),
                                                              .foregroundColor: color, .paragraphStyle: p])
        }
        func height(_ a: NSAttributedString) -> CGFloat {
            ceil(a.boundingRect(with: CGSize(width: box.width, height: 4000), options: opts, context: nil).height)
        }
        if c.now.isEmpty {
            text(c.note.isEmpty ? "מקשיב..." : c.note, 54 * c.scale, UIColor(white: 0.8, alpha: 1)).draw(with: box, options: opts, context: nil)
            return
        }
        let dim = UIColor(white: 0.62, alpha: 1), copper = UIColor(red: 0.94, green: 0.65, blue: 0.49, alpha: 1)
        var pt = 58 * c.scale
        var previous = c.previous
        var rows: [NSAttributedString] = []
        while true {
            rows = []
            if !c.note.isEmpty { rows.append(text(c.note, 34, copper, bold: false)) }
            if !previous.isEmpty { rows.append(text(previous, pt * 0.8, dim, bold: false)) }
            rows.append(text(c.now, pt, .white))
            if !c.heard.isEmpty { rows.append(text(c.heard, 32, copper, bold: false, rtl: false)) }
            let total = rows.map(height).reduce(0, +) + CGFloat(rows.count - 1) * 10
            if total <= box.height || pt < 30 { break }
            if !previous.isEmpty, pt < 50 * c.scale { previous = ""; pt = 58 * c.scale } else { pt -= 3 }  // the line being spoken wins
        }
        var y = box.minY
        for a in rows {
            let h = height(a)
            a.draw(with: CGRect(x: box.minX, y: y, width: box.width, height: h), options: opts, context: nil)
            y += h + 10
        }
    }

    static func frame(_ c: Content) -> CMSampleBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        paint(c, in: ctx)
        var fmt: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fmt)
        guard let fmt else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fmt, sampleTiming: &timing, sampleBufferOut: &sb)
        if let sb, let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }

    // MARK: Picture in Picture

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in self.wantsOpen = false; self.isOpen = true; self.onChange(true) }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in self.isOpen = false; self.onChange(false) }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize s: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval i: CMTime, completion done: @escaping () -> Void) { done() }
}
