import AVFoundation
import AudioToolbox
import Foundation

/// The broadcast extension hands raw 16 kHz mono PCM to the app over this loopback port.
/// (Loopback instead of an App Group: a sideloaded build has no entitlements to rely on.)
enum Loopback {
    static let port: UInt16 = 47813
}

/// Turns any linear PCM layout into mono floats.
enum PCM {
    static func mono(_ list: UnsafeMutableAudioBufferListPointer, _ f: AudioStreamBasicDescription) -> [Float] {
        guard f.mFormatID == kAudioFormatLinearPCM, f.mChannelsPerFrame > 0 else { return [] }
        let isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let big = f.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let bytes = Int(f.mBitsPerChannel / 8)
        guard (isFloat && bytes == 4) || (!isFloat && (bytes == 2 || bytes == 4)) else { return [] }
        var out: [Float] = []
        var streams = 0
        for buf in list {
            guard let base = buf.mData else { continue }
            let ch = max(1, Int(buf.mNumberChannels))
            let frames = Int(buf.mDataByteSize) / (bytes * ch)
            if out.isEmpty { out = [Float](repeating: 0, count: frames) }
            let raw = UnsafeRawPointer(base)
            for i in 0..<min(frames, out.count) {
                for c in 0..<ch {
                    let p = (i * ch + c) * bytes
                    let v: Float
                    if bytes == 2 {
                        let u = raw.loadUnaligned(fromByteOffset: p, as: UInt16.self)
                        v = Float(Int16(bitPattern: big ? UInt16(bigEndian: u) : UInt16(littleEndian: u))) / 32768
                    } else {
                        let u = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                        let n = big ? UInt32(bigEndian: u) : UInt32(littleEndian: u)
                        v = isFloat ? Float(bitPattern: n) : Float(Int32(bitPattern: n)) / 2_147_483_648
                    }
                    out[i] += v
                }
            }
            streams += ch
        }
        if streams > 1 { let k = 1 / Float(streams); for i in out.indices { out[i] *= k } }
        return out
    }
}

/// Area-averaging resampler to 16 kHz Int16. Keeps its phase between calls, so chunks join without clicks.
struct Downsampler {
    static let rate = 16_000.0
    private var acc = 0.0, filled = 0.0

    mutating func push(_ mono: [Float], rate: Double) -> Data {
        guard rate > 0 else { return Data() }
        let ratio = rate / Self.rate
        var out = Data(capacity: Int(Double(mono.count) / ratio + 2) * 2)
        for s in mono {
            var left = 1.0
            while left > 1e-9 {
                let take = min(ratio - filled, left)
                acc += Double(s) * take
                filled += take
                left -= take
                if filled >= ratio - 1e-9 {
                    let v = max(-1, min(1, acc / ratio))
                    withUnsafeBytes(of: Int16(v * 32767).littleEndian) { out.append(contentsOf: $0) }
                    acc = 0; filled = 0
                }
            }
        }
        return out
    }
}
