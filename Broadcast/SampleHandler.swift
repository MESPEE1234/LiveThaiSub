import Accelerate
import CoreMedia
import Foundation
import Network
import ReplayKit

/// Runs in its own process with a ~50 MB memory limit, so it only shrinks and forwards;
/// all recognition happens in the app.
final class SampleHandler: RPBroadcastSampleHandler {
    private let link = AppLink()
    private let downsampler = PCMDownsampler()
    private var lastFrame = 0.0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        link.onGiveUp = { [weak self] in
            self?.finishBroadcastWithError(NSError(domain: "LiveThaiSub", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "ติดต่อแอปซับไทยสดไม่ได้ ให้เปิดแอปค้างไว้แล้วเริ่มใหม่",
            ]))
        }
        link.start()
    }

    override func broadcastFinished() { link.stop() }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        switch type {
        case .video: video(sampleBuffer)
        case .audioApp: audio(sampleBuffer)
        default: break  // the microphone is never used
        }
    }

    private func video(_ sampleBuffer: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrame >= 0.33, link.wantsFrame,
              let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        let orientation = (CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString,
                                           attachmentModeOut: nil) as? NSNumber)?.uint8Value ?? 1
        autoreleasepool {
            if let frame = Self.shrink(image, longSide: 1600, orientation: orientation) {
                link.sendFrame(frame.encoded())
            }
        }
    }

    /// Uses only the brightness plane: enough for OCR, and cheap.
    private static func shrink(_ image: CVPixelBuffer, longSide: Int, orientation: UInt8) -> GrayFrame? {
        guard CVPixelBufferGetPlaneCount(image) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(image, 0), h = CVPixelBufferGetHeightOfPlane(image, 0)
        guard w > 0, h > 0 else { return nil }
        let scale = min(1, Double(longSide) / Double(max(w, h)))
        let outW = max(1, Int(Double(w) * scale)), outH = max(1, Int(Double(h) * scale))
        var source = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w),
                                   rowBytes: CVPixelBufferGetBytesPerRowOfPlane(image, 0))
        var pixels = Data(count: outW * outH)
        let status: vImage_Error = pixels.withUnsafeMutableBytes { raw in
            var target = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(outH),
                                       width: vImagePixelCount(outW), rowBytes: outW)
            return vImageScale_Planar8(&source, &target, nil, vImage_Flags(kvImageNoFlags))
        }
        guard status == kvImageNoError else { return nil }
        return GrayFrame(width: outW, height: outH, orientation: orientation, pixels: pixels)
    }

    private func audio(_ sampleBuffer: CMSampleBuffer) {
        guard link.wantsAudio,
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }
        var bytes = Data(count: length)
        let status: OSStatus = bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard status == kCMBlockBufferNoErr else { return }
        let flags = asbd.mFormatFlags
        let pcm = downsampler.process(bytes, format: PCMFormat(
            sampleRate: asbd.mSampleRate,
            channels: Int(asbd.mChannelsPerFrame),
            bitsPerSample: Int(asbd.mBitsPerChannel),
            isFloat: flags & kAudioFormatFlagIsFloat != 0,
            isBigEndian: flags & kAudioFormatFlagIsBigEndian != 0,
            isInterleaved: flags & kAudioFormatFlagIsNonInterleaved == 0))
        if !pcm.isEmpty { link.sendAudio(pcm) }
    }
}

/// Loopback connection to the app, reconnecting while the broadcast runs.
private final class AppLink {
    var onGiveUp: (() -> Void)?

    private let queue = DispatchQueue(label: "app-link")
    private let lock = NSLock()
    private var connection: NWConnection?
    private var parser = Wire.Parser()
    private var stopped = false
    private var disconnectedSince = ProcessInfo.processInfo.systemUptime
    private var pendingAudio = 0

    // Read from ReplayKit's threads, written on `queue`; guarded by `lock`.
    private var mode: CaptureMode?
    private var frameCredit = false

    var wantsFrame: Bool { lock.withLock { mode == .subtitles && frameCredit } }
    var wantsAudio: Bool { lock.withLock { mode == .audio } }

    func start() { queue.async { self.connect() } }

    func stop() {
        queue.async {
            self.stopped = true
            self.connection?.cancel()
            self.connection = nil
        }
    }

    func sendFrame(_ payload: Data) {
        lock.withLock { frameCredit = false }
        queue.async { self.connection?.send(content: Wire.encode(.frame, payload), completion: .contentProcessed { _ in }) }
    }

    func sendAudio(_ payload: Data) {
        queue.async {
            // Drop audio rather than grow without bound if the app stalls (about 8 s).
            guard let connection = self.connection, self.pendingAudio < 256_000 else { return }
            self.pendingAudio += payload.count
            connection.send(content: Wire.encode(.audio, payload), completion: .contentProcessed { [weak self] _ in
                self?.pendingAudio -= payload.count
            })
        }
    }

    private func connect() {
        guard !stopped else { return }
        guard ProcessInfo.processInfo.systemUptime - disconnectedSince < 12 else {
            stopped = true
            onGiveUp?()
            return
        }
        parser = Wire.Parser()
        pendingAudio = 0
        let c = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.connection else { return }
            switch state {
            case .ready:
                c.send(content: Wire.encode(.hello, Wire.magic), completion: .contentProcessed { _ in })
                self.receive(c)
            case .waiting, .failed: self.retry(c)
            default: break
            }
        }
        c.start(queue: queue)
    }

    private func retry(_ c: NWConnection) {
        guard c === connection else { return }
        connection = nil
        c.cancel()
        lock.withLock {
            if mode != nil { disconnectedSince = ProcessInfo.processInfo.systemUptime }
            mode = nil
            frameCredit = false
        }
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.connect() }
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            if let data, let messages = try? self.parser.append(data) {
                for message in messages {
                    switch message.kind {
                    case .config:
                        if let config = try? JSONDecoder().decode(CaptureConfig.self, from: message.payload) {
                            self.lock.withLock {
                                self.mode = config.mode
                                self.frameCredit = true
                            }
                        }
                    case .ack: self.lock.withLock { self.frameCredit = true }
                    default: break
                    }
                }
            }
            if done || error != nil { self.retry(c) } else { self.receive(c) }
        }
    }
}
