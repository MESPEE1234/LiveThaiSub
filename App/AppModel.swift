import Combine
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var mode: CaptureMode { didSet { save("mode", mode.rawValue); applyMode() } }
    @Published var sourceID: String { didSet { save("source", sourceID); applyLanguages() } }
    @Published var targetID: String { didSet { save("target", targetID); applyLanguages() } }
    @Published var area: SubtitleArea { didSet { save("area", area.rawValue); resetText() } }
    @Published var longWindow: Bool { didSet { save("long", longWindow); window.setLong(longWindow) } }
    @Published var bottomFraction: Double { didSet { save("bottom", bottomFraction) } }
    @Published var textSide: TextSide { didSet { save("side", textSide.rawValue); window.setSide(textSide) } }
    @Published var overlayFont: Double { didSet { save("overlayFont", overlayFont); overlay.setStyle(font: overlayFont, shade: overlayShade) } }
    @Published var overlayShade: Double { didSet { save("overlayShade", overlayShade); overlay.setStyle(font: overlayFont, shade: overlayShade) } }
    @Published private(set) var browsing = false
    @Published var fontSize: Double { didSet { save("font", fontSize); window.setFontSize(fontSize) } }
    @Published var engine: Engine { didSet { save("engine", engine.rawValue); translator.engine = engine } }
    @Published var googleKey: String { didSet { save("googleKey", googleKey); translator.googleKey = googleKey } }

    @Published private(set) var capturing = false
    @Published private(set) var original = ""
    @Published private(set) var translated = ""
    @Published private(set) var lastError: String?
    @Published private(set) var frames = 0
    @Published private(set) var ocrMilliseconds = 0
    @Published private(set) var turnNote = "-"
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var audioPackets = 0

    let translator = Translator()
    let window = FloatingWindow()
    let browser = Browser()
    let overlay = SubtitleOverlay()
    private var focus: ReadRegion?
    private let server = LoopbackServer()
    private let reader = SubtitleReader()
    private let speech = SpeechReader()
    private var tracker = SubtitleTracker()
    private var speechClear: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    init() {
        let d = UserDefaults.standard
        let arguments = ProcessInfo.processInfo.arguments
        mode = arguments.contains("audio") ? .audio : CaptureMode(rawValue: d.string(forKey: "mode") ?? "") ?? .subtitles
        sourceID = d.string(forKey: "source") ?? "en"
        targetID = d.string(forKey: "target") ?? "th"
        area = SubtitleArea(rawValue: d.string(forKey: "area") ?? "") ?? (d.bool(forKey: "whole") ? .whole : .bottom)
        longWindow = d.bool(forKey: "long")
        textSide = TextSide(rawValue: d.string(forKey: "side") ?? "") ?? .center
        overlayFont = d.object(forKey: "overlayFont") as? Double ?? 22
        overlayShade = d.object(forKey: "overlayShade") as? Double ?? 0.3
        bottomFraction = d.object(forKey: "bottom") as? Double ?? 0.5
        fontSize = d.object(forKey: "font") as? Double ?? 64
        engine = Engine(rawValue: d.string(forKey: "engine") ?? "") ?? .apple
        googleKey = d.string(forKey: "googleKey") ?? ""

        translator.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        window.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        translator.engine = engine
        translator.googleKey = googleKey
        window.setFontSize(fontSize)
        window.setLong(longWindow)
        window.setSide(textSide)
        overlay.setStyle(font: overlayFont, shade: overlayShade)
        browser.onFocus = { [weak self] region in self?.focus = region }

        if demo {
            capturing = true
            original = "Where have you been all night?"
            translated = "คุณไปอยู่ที่ไหนมาทั้งคืน?"
            window.show(translated)
            if arguments.contains("browser") { openBrowser() }
            return
        }
        connect()
        applyLanguages()
        applyMode()
        server.start()
    }

    private func save(_ key: String, _ value: Any) { UserDefaults.standard.set(value, forKey: key) }

    private func connect() {
        let report: @Sendable (String) -> Void = { [weak self] message in Task { @MainActor in self?.lastError = message } }
        server.onError = report
        speech.onError = report
        translator.onError = report
        window.onError = report

        server.onConnected = { [weak self] on in Task { @MainActor in self?.connectionChanged(on) } }
        server.onFrame = { [weak self] frame in Task { @MainActor in self?.handle(frame) } }
        // A plain queue hop, because audio must stay in order.
        server.onAudio = { [weak self] data in DispatchQueue.main.async { self?.handle(data) } }
        speech.onText = { [weak self] text in Task { @MainActor in self?.heard(text) } }
        speech.onLevel = { [weak self] level in Task { @MainActor in self?.audioLevel = level } }
        translator.onResult = { [weak self] original, text in self?.present(original, text) }
    }

    private func connectionChanged(_ on: Bool) {
        capturing = on
        lastError = nil
        frames = 0
        audioPackets = 0
        resetText()
        window.show(on ? "กำลังรอ\(mode == .subtitles ? "ซับ" : "เสียงพูด")…" : "หยุดแล้ว")
        overlay.setText(on ? "กำลังรอ\(mode == .subtitles ? "ซับ" : "เสียงพูด")… ลากแถบนี้ได้" : "")
        if on && !browsing && !window.isOpen { window.open() }
        if !on { speech.stop() }
    }

    private func applyMode() {
        guard !demo else { return }
        server.setConfig(CaptureConfig(mode: mode))
        resetText()
        speech.stop()
        if mode == .audio {
            Task {
                if await !SpeechReader.authorise() {
                    lastError = "ยังไม่ได้อนุญาตการรู้จำเสียงพูด เปิดได้ที่ การตั้งค่า > แอป > ซับไทยสด"
                }
            }
        }
    }

    private func applyLanguages() {
        guard !demo else { return }
        tracker.ignoreThai = targetID == "th"
        resetText()
        translator.setLanguages(source: sourceID, target: targetID)
        speech.setLanguage(Language.source(sourceID).speechLocale)
    }

    private func resetText() {
        guard !demo else { return }
        tracker.reset()
        translator.cancelPending()
        speechClear?.cancel()
        original = ""
        translated = ""
        tracker.ownText = ""
    }

    // MARK: Subtitles

    private func handle(_ frame: GrayFrame) {
        guard mode == .subtitles else { server.requestNextFrame(); return }
        frames += 1
        let settings = SubtitleReader.Settings(languages: Language.source(sourceID).visionCodes, targetIsThai: targetID == "th",
                                               area: area, fraction: bottomFraction,
                                               focus: browsing ? focus : nil)
        reader.read(frame, settings: settings) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.server.requestNextFrame()
                self.ocrMilliseconds = result.milliseconds
                self.turnNote = result.turnNote
                if let error = result.error { self.lastError = "อ่านซับ: \(error)" }
                guard self.mode == .subtitles else { return }
                self.tracker.ignoreStaticText = self.area == .whole
                switch self.tracker.update(result.lines, now: ProcessInfo.processInfo.systemUptime) {
                case .none: break
                case .show(let text):
                    self.original = text
                    self.translator.translate(text)
                case .clear:
                    self.translator.cancelPending()
                    self.original = ""
                    self.translated = ""
                    self.window.show("")
                    self.overlay.setText("")
                }
            }
        }
    }

    // MARK: Audio

    private func handle(_ audio: Data) {
        guard mode == .audio else { return }
        audioPackets += 1
        speech.append(audio)
    }

    private func heard(_ text: String) {
        guard mode == .audio else { return }
        original = text
        translator.translate(text)
        speechClear?.cancel()
        speechClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            self.original = ""
            self.translated = ""
            self.window.show("")
            self.overlay.setText("")
        }
    }

    private func present(_ source: String, _ text: String) {
        // The line may have gone off screen while it was being translated.
        guard capturing, !original.isEmpty else { return }
        translated = text
        tracker.ownText = text
        window.show(text)
        overlay.setText(text)
    }

    // MARK: Browser

    func openBrowser() {
        browsing = true
        if window.isOpen { window.close() }
        overlay.show()
        overlay.setText(demo ? translated : capturing ? "" : "คำแปลจะขึ้นตรงนี้ ลากไปวางได้")
    }

    func closeBrowser() {
        browser.stop()
        overlay.hide()
        focus = nil
        browsing = false
    }

    var report: String {
        """
        โหมด: \(mode == .subtitles ? "ซับ" : "เสียง") | \(sourceID) → \(targetID) | \(engine.rawValue)
        แชร์จอ: \(capturing ? "เชื่อมแล้ว" : "ยังไม่เชื่อม") | หน้าต่างลอย: \(window.isOpen ? "เปิด" : "ปิด")
        ภาพ: \(frames) | OCR: \(ocrMilliseconds) ms | เสียง: \(audioPackets) ชุด, ระดับ \(String(format: "%.3f", audioLevel))
        อ่าน: \(area.rawValue) \(Int(bottomFraction * 100))% | ทิศภาพ: \(turnNote)
        ภาษา: \(translator.status)
        ต้นฉบับ: \(original.isEmpty ? "-" : original)
        ข้อผิดพลาด: \(lastError ?? "-")
        v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") | \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        """
    }
}
