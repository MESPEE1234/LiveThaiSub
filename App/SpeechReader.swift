import AVFoundation
import Speech

/// Turns the clip's audio into running text. Everything runs on `queue`.
final class SpeechReader {
    var onText: (@Sendable (String) -> Void)?
    var onError: (@Sendable (String) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?

    private let queue = DispatchQueue(label: "speech")
    private var recogniser: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var requestStarted = 0.0
    private var quickFailures = 0
    private var retryAfter = 0.0
    private var segmenter = SpeechSegmenter()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    static func authorise() async -> Bool {
        await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    func setLanguage(_ locale: String) {
        queue.async {
            self.end()
            self.quickFailures = 0
            self.retryAfter = 0
            self.recogniser = SFSpeechRecognizer(locale: Locale(identifier: locale))
        }
    }

    func stop() { queue.async { self.end() } }

    func append(_ pcm: Data) {
        queue.async {
            let samples = PCMDownsampler.floats(from: pcm)
            guard !samples.isEmpty else { return }
            let level = PCMDownsampler.rms(samples)
            self.onLevel?(level)

            if self.request != nil {
                // The server recogniser stops at one minute; the on-device one benefits from fresh starts too.
                let tooLong = self.now - self.requestStarted > 50
                if self.segmenter.shouldRestart(now: self.now) || (tooLong && level < 0.01) || self.now - self.requestStarted > 57 {
                    self.end()
                }
            }
            // Wait for sound before opening a request, otherwise silence only produces errors.
            if self.request == nil {
                guard level > 0.004, self.now >= self.retryAfter else { return }
                self.begin()
            }
            guard let request = self.request,
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            request.append(buffer)
        }
    }

    private func begin() {
        guard let recogniser, recogniser.isAvailable else {
            retryAfter = now + 3
            onError?("ระบบถอดเสียงภาษานี้ยังไม่พร้อม")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recogniser.supportsOnDeviceRecognition
        self.request = request
        generation += 1
        requestStarted = now
        segmenter.reset()
        let current = generation
        task = recogniser.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            self.queue.async {
                guard current == self.generation else { return }
                if let text, let live = self.segmenter.update(text, now: self.now) {
                    self.quickFailures = 0
                    self.onText?(live)
                }
                if let error {
                    if self.now - self.requestStarted < 3 { self.quickFailures += 1 }
                    if self.quickFailures >= 4 {
                        self.retryAfter = self.now + 5
                        self.onError?("ถอดเสียง: \(error.localizedDescription)")
                    }
                    self.end()
                } else if final {
                    self.end()
                }
            }
        }
    }

    private func end() {
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        segmenter.reset()
    }
}
