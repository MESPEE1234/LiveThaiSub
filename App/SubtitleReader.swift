import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Vision

/// OCR for one frame at a time.
final class SubtitleReader {
    struct Settings {
        var languages: [String]
        var targetIsThai: Bool
        var wholeScreen: Bool
        var bottomFraction: Double
    }

    struct Result {
        var lines: [OCRLine]
        var milliseconds: Int
        var error: String?
    }

    private let queue = DispatchQueue(label: "ocr", qos: .userInitiated)
    private var cpuOnly = false
    private var supported: Set<String> = []

    func read(_ frame: GrayFrame, settings: Settings, completion: @escaping @Sendable (Result) -> Void) {
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            let result = autoreleasepool { self.recognise(frame, settings) }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            completion(Result(lines: result.0, milliseconds: ms, error: result.1))
        }
    }

    private func recognise(_ frame: GrayFrame, _ settings: Settings) -> ([OCRLine], String?) {
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: frame.width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return ([], "สร้างภาพไม่ได้") }

        let orientation = CGImagePropertyOrientation(rawValue: UInt32(frame.orientation)) ?? .up
        let height = settings.wholeScreen ? 1 : settings.bottomFraction
        do {
            return (try perform(image, orientation, height, settings), nil)
        } catch {
            // iOS can refuse GPU work while the app is in the background.
            guard !cpuOnly else { return ([], error.localizedDescription) }
            cpuOnly = true
            do { return (try perform(image, orientation, height, settings), nil) }
            catch { return ([], error.localizedDescription) }
        }
    }

    private func perform(_ image: CGImage, _ orientation: CGImagePropertyOrientation, _ height: Double,
                         _ settings: Settings) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Thai is recognised too, so our own floating window can be told apart and skipped.
        if supported.isEmpty { supported = Set((try? request.supportedRecognitionLanguages()) ?? []) }
        let wanted = settings.languages + (settings.targetIsThai ? ["th-TH"] : [])
        let usable = wanted.filter { supported.contains($0) }
        if !usable.isEmpty { request.recognitionLanguages = usable }
        request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: height)
        if cpuOnly, let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                for device in devices {
                    if case .cpu = device { request.setComputeDevice(device, for: stage) }
                }
            }
        }
        try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox  // relative to the region, origin bottom-left
            return OCRLine(text: best.string, confidence: best.confidence,
                           x: Double(box.minX), y: 1 - Double(box.midY) * height)
        }
    }
}
