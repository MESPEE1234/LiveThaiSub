import AVFoundation
import AVKit
import SwiftUI
import UIKit

enum TextSide: String, CaseIterable { case left, center, right }

final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Picture-in-Picture is the only way iOS lets one app float over another,
/// so the translation is drawn as video frames.
@MainActor
final class FloatingWindow: NSObject, ObservableObject {
    @Published private(set) var isOpen = false
    var onError: ((String) -> Void)?

    let view = SampleBufferView()
    private var controller: AVPictureInPictureController?
    private var keepAlive = SilentAudio()
    private var timer: Timer?
    private var text = ""
    private var side = TextSide.center
    private var fontSize: CGFloat = 64
    private var pool: CVPixelBufferPool?
    @Published private(set) var canvas = CGSize(width: 1080, height: 300)

    override init() {
        super.init()
        view.displayLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        show("คำแปลจะขึ้นตรงนี้")
        // iOS expects a steady stream of frames; one per second is enough for still text.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.draw() }
        }
    }

    func setFontSize(_ size: Double) {
        fontSize = size
        draw()
    }

    func setSide(_ new: TextSide) {
        side = new
        draw()
    }

    func setLong(_ long: Bool) {
        canvas = long ? CGSize(width: 1600, height: 170) : CGSize(width: 1080, height: 300)
        pool = nil
        draw()
    }

    func show(_ new: String) {
        text = new
        draw()
    }

    func open() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onError?("เครื่องนี้ไม่รองรับหน้าต่างลอย")
            return
        }
        do { try keepAlive.start() } catch { onError?("เสียงพื้นหลัง: \(error.localizedDescription)") }
        if controller == nil {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: view.displayLayer, playbackDelegate: self)
            let c = AVPictureInPictureController(contentSource: source)
            c.delegate = self
            c.requiresLinearPlayback = true
            c.canStartPictureInPictureAutomaticallyFromInline = true
            controller = c
        }
        draw()
        startWhenPossible(attempts: 20)
    }

    func close() {
        controller?.stopPictureInPicture()
        keepAlive.stop()
    }

    private func startWhenPossible(attempts: Int) {
        guard let controller, !controller.isPictureInPictureActive else { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.startWhenPossible(attempts: attempts - 1)
            }
        } else {
            onError?("เปิดหน้าต่างลอยไม่ได้ ลองกดอีกครั้ง")
        }
    }

    private func draw() {
        guard let pixels = makePixelBuffer() else { return }
        render(into: pixels)
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &description)
        guard let description else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: description,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let entry = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(entry, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = view.displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    private func makePixelBuffer() -> CVPixelBuffer? {
        if pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(canvas.width),
                kCVPixelBufferHeightKey: Int(canvas.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    private func render(into pixels: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: Int(canvas.width), height: Int(canvas.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        let bounds = CGRect(origin: .zero, size: canvas)
        context.setFillColor(UIColor.black.cgColor)
        context.fill(bounds)
        context.translateBy(x: 0, y: canvas.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        let area = bounds.insetBy(dx: 36, dy: 16)
        let style = NSMutableParagraphStyle()
        style.alignment = side == .left ? .left : side == .right ? .right : .center
        style.lineBreakMode = .byWordWrapping
        var size = fontSize
        var string = NSAttributedString()
        var needed = CGRect.zero
        while true {
            string = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: UIColor.white, .paragraphStyle: style,
            ])
            needed = string.boundingRect(with: CGSize(width: area.width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if needed.height <= area.height || size <= 26 { break }
            size -= 4
        }
        let top = max(area.minY, area.midY - needed.height / 2)
        string.draw(with: CGRect(x: area.minX, y: top, width: area.width, height: area.height),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}

extension FloatingWindow: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isOpen = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isOpen = false }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.onError?("หน้าต่างลอย: \(message)") }
    }
}

extension FloatingWindow: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) { completionHandler() }
}

/// Plays silence, mixed with other apps, so iOS keeps this app running behind the clip.
private final class SilentAudio {
    private var engine: AVAudioEngine?
    private var observers: [NSObjectProtocol] = []

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
        if observers.isEmpty {
            for name in [AVAudioSession.interruptionNotification, .AVAudioEngineConfigurationChange,
                         AVAudioSession.mediaServicesWereResetNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    if type == AVAudioSession.InterruptionType.began.rawValue { return }
                    guard let self, self.engine != nil else { return }
                    try? AVAudioSession.sharedInstance().setActive(true)
                    try? self.play()
                })
            }
        }
        if engine?.isRunning != true { try play() }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func play() throws {
        engine?.stop()
        let engine = AVAudioEngine()
        self.engine = engine
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100  // zero-filled
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }
}

struct FloatingPreview: UIViewRepresentable {
    let window: FloatingWindow
    func makeUIView(context: Context) -> SampleBufferView { window.view }
    func updateUIView(_ uiView: SampleBufferView, context: Context) {}
}
