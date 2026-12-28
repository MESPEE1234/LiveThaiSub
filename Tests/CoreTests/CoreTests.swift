import XCTest
@testable import Core

final class CoreTests: XCTestCase {
    private func line(_ t: String, y: Double = 0.9, x: Double = 0.1, c: Float = 0.9) -> OCRLine {
        OCRLine(text: t, confidence: c, x: x, y: y)
    }

    func testWireSurvivesArbitraryChunks() throws {
        let frame = GrayFrame(width: 300, height: 2, orientation: 6, pixels: Data((0..<600).map { UInt8($0 % 256) }))
        let stream = Wire.encode(.hello, Wire.magic) + Wire.encode(.ack) + Wire.encode(.frame, frame.encoded())
        for size in [1, 3, 7, 1000] {
            var parser = Wire.Parser(), got: [Wire.Message] = []
            var i = 0
            while i < stream.count {
                got += try parser.append(stream.subdata(in: i..<min(i + size, stream.count)))
                i += size
            }
            XCTAssertEqual(got.map(\.kind), [.hello, .ack, .frame])
            XCTAssertEqual(GrayFrame(decoding: got[2].payload), frame)
        }
        var bad = Wire.Parser()
        XCTAssertThrowsError(try bad.append(Data([99, 0, 0, 0, 0])))
    }

    func testDownsampleBigEndianStereo() {
        // 1 s of 440 Hz, 44.1 kHz stereo big-endian Int16, fed in uneven pieces.
        var input = Data()
        for i in 0..<44_100 {
            let v = UInt16(bitPattern: Int16(sin(Double(i) * 2 * .pi * 440 / 44_100) * 16_000))
            for _ in 0..<2 { input.append(UInt8(v >> 8)); input.append(UInt8(v & 255)) }
        }
        let format = PCMFormat(sampleRate: 44_100, channels: 2, bitsPerSample: 16, isFloat: false, isBigEndian: true, isInterleaved: true)
        let d = PCMDownsampler()
        var out = Data(), i = 0
        while i < input.count { out += d.process(input.subdata(in: i..<min(i + 4096, input.count)), format: format); i += 4096 }
        let samples = PCMDownsampler.floats(from: out)
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 2)
        XCTAssertEqual(PCMDownsampler.rms(samples), 0.345, accuracy: 0.01)
        let crossings = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(crossings), 440, accuracy: 2)
    }

    func testSameSubtitleIsShownOnceDespiteNoise() {
        var t = SubtitleTracker()
        XCTAssertEqual(t.update([line("Where have you been all night?")], now: 0), .show("Where have you been all night?"))
        XCTAssertEqual(t.update([line("Where have you been all nlght?")], now: 0.3), .none)
        XCTAssertEqual(t.update([line("I was at home.")], now: 0.6), .show("I was at home."))
        XCTAssertEqual(t.update([], now: 1.0), .none)
        XCTAssertEqual(t.update([], now: 2.5), .clear)
        XCTAssertEqual(t.update([], now: 3.0), .none)
        XCTAssertEqual(t.update([line("I was at home.")], now: 3.3), .show("I was at home."))
    }

    func testLinesAreJoinedInReadingOrder() {
        var t = SubtitleTracker()
        XCTAssertEqual(t.update([line("second line", y: 0.95), line("First line", y: 0.90)], now: 0), .show("First line second line"))
    }

    func testOwnWindowIsNotTranslatedAgain() {
        var t = SubtitleTracker()
        XCTAssertEqual(t.update([line("คุณไปไหนมา"), line("Hello there", y: 0.8)], now: 0), .show("Hello there"))
        var en = SubtitleTracker()
        en.ignoreThai = false
        en.ownText = "Where did you go last night?"
        XCTAssertEqual(en.update([line("Where did you"), line("go last night?")], now: 0), .none)
    }

    func testStaticTextIsIgnoredInWholeScreenMode() {
        var t = SubtitleTracker()
        t.ignoreStaticText = true
        var now = 0.0
        while now < 9 { _ = t.update([line("Watch Later", y: 0.1)], now: now); now += 0.5 }
        XCTAssertEqual(t.update([line("Watch Later", y: 0.1), line("Come with me")], now: now), .show("Come with me"))
    }

    func testPausedVideoKeepsItsTranslation() {
        var t = SubtitleTracker()
        t.ignoreStaticText = true
        _ = t.update([line("Do not move")], now: 0)
        var now = 0.5
        while now < 30 { XCTAssertEqual(t.update([line("Do not move")], now: now), .none); now += 0.5 }
    }

    func testSpeechSegmenter() {
        var s = SpeechSegmenter()
        XCTAssertEqual(s.update("hello", now: 0), "hello")
        XCTAssertNil(s.update("hello", now: 0.2))
        XCTAssertFalse(s.shouldRestart(now: 1))
        XCTAssertTrue(s.shouldRestart(now: 1.5))
        s.reset()
        XCTAssertFalse(s.shouldRestart(now: 9))
        var full = "", last = ""
        for i in 0..<80 {
            full += "word\(i) "
            last = s.update(full, now: Double(i)) ?? last
            XCTAssertLessThanOrEqual(last.count, SpeechSegmenter.maxCharacters)
            XCTAssertTrue(last.hasPrefix("word"))
        }
        XCTAssertTrue(last.hasSuffix("word79"))
        XCTAssertEqual(s.update("fresh start", now: 90), "fresh start")
        // No spaces (Japanese, Chinese)
        s.reset()
        XCTAssertEqual(s.update(String(repeating: "字", count: 200), now: 91)?.count, SpeechSegmenter.keepCharacters)
    }
}
