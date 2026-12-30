import AVFoundation
import AudioToolbox
import XCTest
@testable import LiveSubs

final class LiveSubsTests: XCTestCase {
    func testFillerNeverShows() {
        var e = SubtitleEngine()
        var seen: [String] = []
        for d in ["ככה אנחנו עושים את זה.", " הו,", " הוא", " אמר", " שלום.", " אה,", " ", "0.05", " מילימטר"] { e.append(d); seen.append(e.shown.now) }
        XCTAssertFalse(seen.contains { $0.contains("הו,") || $0.hasSuffix("הו") || $0.contains("אה") }, "\(seen)")
        e.flush()
        XCTAssertTrue(e.lines.joined(separator: " ").contains("הוא אמר שלום"))
        XCTAssertTrue(e.lines.joined(separator: " ").contains("0.05 מילימטר"))
    }

    func testClosedLinesNeverChangeAndNothingIsLost() {
        let src = "גם היום, בערך בשמונה וחצי, הוא אמר שיבואו לאסוף אותי. אבל יורד שלג, אז אולי שוב, כמו אתמול, השמונה וחצי האלה יהפכו לתשע, מי יודע. בקיץ, למשל, אפשר להגיע בנפרד ולהיפגש במקום ולדבר על כל הדברים שאנחנו עושים ביחד בסדנה בלי הפסקה בכלל"
        var e = SubtitleEngine(), before: [String] = []
        for ch in src { e.append(String(ch)); XCTAssertEqual(Array(e.lines.prefix(before.count)), before); before = e.lines }
        e.flush()
        XCTAssertEqual(e.lines.joined(separator: " "), src)
        XCTAssertTrue(e.lines.allSatisfy { $0.count <= SubtitleEngine.maxLine + 1 })
    }

    func testRepeatedWholeTurnIsNotDoubled() {
        var e = SubtitleEngine()
        e.append("אני ממש מחכה לזה"); e.append("אני ממש מחכה לזה כל היום"); e.flush()
        XCTAssertEqual(e.lines, ["אני ממש מחכה לזה כל היום"])
    }

    func testServerMessages() {
        let j = #"{"serverContent":{"inputTranscription":{"text":"雪"},"outputTranscription":{"text":"שלג","languageCode":"he"},"turnComplete":true}}"#
        XCTAssertEqual(ServerEvent.parse(Data(j.utf8)), ServerEvent(turnEnded: true, heard: "雪", translated: "שלג"))
        XCTAssertTrue(ServerEvent.parse(Data(#"{"setupComplete":{}}"#.utf8)).ready)
        XCTAssertTrue(ServerEvent.parse(Data(#"{"goAway":{"timeLeft":"50s"}}"#.utf8)).goAway)
        XCTAssertEqual(ServerEvent.parse(Data("junk".utf8)), ServerEvent())
    }

    func testFailures() {
        XCTAssertEqual(Failure.classify(code: 1007, reason: "API key not valid. Please pass a valid API key.", wasReady: false), .badKey)
        XCTAssertEqual(Failure.classify(code: 1011, reason: "You exceeded your current quota", wasReady: true), .quota)
        XCTAssertEqual(Failure.classify(code: 1007, reason: "Unknown name x", wasReady: false), .badSetup("Unknown name x"))
        XCTAssertEqual(Failure.classify(code: 1006, reason: "", wasReady: true), .network)
    }

    func testBigEndianStereoAndResampling() {
        // ReplayKit's app audio is usually 44.1 kHz, stereo, 16-bit big endian.
        let frames = 44_100
        var raw = [Int16](repeating: 0, count: frames * 2)
        for i in 0..<frames { let v = Int16(12_000 * sin(2 * .pi * 440 * Double(i) / 44_100)); raw[i * 2] = v.bigEndian; raw[i * 2 + 1] = v.bigEndian }
        let f = AudioStreamBasicDescription(mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var mono: [Float] = []
        raw.withUnsafeMutableBytes { p in
            var l = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(p.count), mData: p.baseAddress))
            mono = PCM.mono(UnsafeMutableAudioBufferListPointer(&l), f)
        }
        XCTAssertEqual(mono.count, frames)
        var a = Downsampler(), b = Downsampler()
        let whole = a.push(mono, rate: 44_100)
        var parts = Data()
        for s in stride(from: 0, to: frames, by: 1024) { parts.append(b.push(Array(mono[s..<min(frames, s + 1024)]), rate: 44_100)) }
        XCTAssertEqual(whole, parts, "chunk borders must not change the sound")
        let out = whole.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(Double(out.count), 16_000, accuracy: 2)
        let crossings = zip(out, out.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(crossings), 440, accuracy: 2)
        XCTAssertEqual(Double(out.max()!), 12_000, accuracy: 400)
    }

    @MainActor func testFrameDraws() { XCTAssertNotNil(FloatingWindow.frame(.init(previous: "קודם", now: "עכשיו"))) }
}
