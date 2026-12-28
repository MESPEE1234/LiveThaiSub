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
        var area: SubtitleArea
        var fraction: Double
        var focus: ReadRegion?
    }

    struct Result {
        var lines: [OCRLine]
        var milliseconds: Int
        var error: String?
        var turnNote: String
    }

    private let queue = DispatchQueue(label: "ocr", qos: .userInitiated)
    private var cpuOnly = false
    private var supported: Set<String> = []
    /// Learned correction, in quarter turns, for each orientation ReplayKit reports.
    private var corrections: [UInt8: Int] = [:]
    private var emptyReads = 0

    private struct Found {
        var lines: [OCRLine] = []
        var directions: [ScreenTurn.Line] = []
        /// How much was read, and how confidently. Upside-down text scores badly.
        var score: Double { lines.reduce(0) { $0 + Double($1.confidence) * Double(TextTools.key($1.text).count) } }
    }

    func read(_ frame: GrayFrame, settings: Settings, completion: @escaping @Sendable (Result) -> Void) {
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            let result = autoreleasepool { self.recognise(frame, settings) }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let turn = self.corrections[frame.orientation].map { "+\($0 * 90)°" } ?? "ยังไม่รู้"
            completion(Result(lines: result.0, milliseconds: ms, error: result.1, turnNote: "\(frame.orientation) \(turn)"))
        }
    }

    private func recognise(_ frame: GrayFrame, _ settings: Settings) -> ([OCRLine], String?) {
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: frame.width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return ([], "สร้างภาพไม่ได้") }

        do {
            return (try locate(image, frame.orientation, settings), nil)
        } catch {
            // iOS can refuse GPU work while the app is in the background.
            guard !cpuOnly else { return ([], error.localizedDescription) }
            cpuOnly = true
            do { return (try locate(image, frame.orientation, settings), nil) }
            catch { return ([], error.localizedDescription) }
        }
    }

    /// Reads the chosen area, first finding out which way up the screen is when that isn't known.
    private func locate(_ image: CGImage, _ reported: UInt8, _ settings: Settings) throws -> [OCRLine] {
        let turn = corrections[reported]
        guard let turn, emptyReads < 6 else {
            emptyReads = 0
            return try probe(image, reported, from: turn ?? 0, settings)
        }
        let region = ReadRegion.make(area: settings.area, fraction: settings.fraction, focus: settings.focus)
        let found = try perform(image, ScreenTurn.rotate(reported, by: turn), region, settings)
        emptyReads = found.lines.isEmpty ? emptyReads + 1 : 0
        if let extra = ScreenTurn.needed(found.directions), extra != 0 {
            return try probe(image, reported, from: turn, settings)
        }
        return found.lines
    }

    private func probe(_ image: CGImage, _ reported: UInt8, from start: Int, _ settings: Settings) throws -> [OCRLine] {
        var turn = start
        var best = try perform(image, ScreenTurn.rotate(reported, by: turn), ReadRegion(), settings)
        if let extra = ScreenTurn.needed(best.directions), extra != 0 {
            let candidate = try perform(image, ScreenTurn.rotate(reported, by: turn + extra), ReadRegion(), settings)
            if candidate.score >= best.score * 0.8 {
                best = candidate
                turn = (turn + extra) % 4
            }
        }
        // Vision can read upside-down text without saying so; upright text reads clearly better.
        let flipped = try perform(image, ScreenTurn.rotate(reported, by: turn + 2), ReadRegion(), settings)
        if flipped.score > best.score * 1.2 {
            best = flipped
            turn = (turn + 2) % 4
        }
        if best.score >= 8 { corrections[reported] = turn }
        let region = ReadRegion.make(area: settings.area, fraction: settings.fraction, focus: settings.focus)
        return best.lines.filter { region.contains(left: $0.x, middle: $0.y) }
    }

    private func perform(_ image: CGImage, _ exif: UInt8, _ part: ReadRegion, _ settings: Settings) throws -> Found {
        let orientation = CGImagePropertyOrientation(rawValue: UInt32(exif)) ?? .up
        let sideways = exif == 6 || exif == 8
        let width = Double(sideways ? image.height : image.width), height = Double(sideways ? image.width : image.height)
        // Vision measures from the bottom left.
        let region = CGRect(x: max(0, part.x), y: max(0, 1 - part.y - part.height), width: min(1, part.width), height: min(1, part.height))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Thai is recognised too, so our own floating window can be told apart and skipped.
        if supported.isEmpty { supported = Set((try? request.supportedRecognitionLanguages()) ?? []) }
        let wanted = settings.languages + (settings.targetIsThai ? ["th-TH"] : [])
        let usable = wanted.filter { supported.contains($0) }
        if !usable.isEmpty { request.recognitionLanguages = usable }
        request.regionOfInterest = region
        if cpuOnly, let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                for device in devices {
                    if case .cpu = device { request.setComputeDevice(device, for: stage) }
                }
            }
        }
        try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([request])
        var found = Found()
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox  // relative to the region
            found.lines.append(OCRLine(
                text: best.string, confidence: best.confidence, x: Double(region.minX) + Double(box.minX) * Double(region.width),
                y: 1 - (Double(region.minY) + Double(box.midY) * Double(region.height))))
            found.directions.append(ScreenTurn.Line(
                weight: best.confidence >= 0.3 ? TextTools.key(best.string).count : 0,
                dx: Double(observation.topRight.x - observation.topLeft.x) * width * Double(region.width),
                dy: Double(observation.topRight.y - observation.topLeft.y) * height * Double(region.height)))
        }
        return found
    }
}
