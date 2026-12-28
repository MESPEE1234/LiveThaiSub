import Foundation

/// The broadcast extension and the app talk over a loopback TCP socket, so no App Group
/// entitlement is needed (those are fragile with sideloading).
/// Message = 1 byte type + 4 byte big-endian length + payload.
enum Wire {
    static let port: UInt16 = 47821
    static let magic = Data("LTS1".utf8)
    static let maxPayload = 16 * 1024 * 1024

    enum Kind: UInt8 {
        case hello = 1   // extension -> app
        case config = 2  // app -> extension
        case frame = 3   // extension -> app
        case audio = 4   // extension -> app, 16 kHz mono Int16 little-endian
        case ack = 5     // app -> extension: ready for the next frame
    }

    struct Message: Equatable {
        var kind: Kind
        var payload: Data
    }

    enum ParseError: Error { case badKind, tooLarge }

    static func encode(_ kind: Kind, _ payload: Data = Data()) -> Data {
        var out = Data(capacity: 5 + payload.count)
        out.append(kind.rawValue)
        let n = UInt32(payload.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)])
        out.append(payload)
        return out
    }

    struct Parser {
        private var buffer = Data()

        mutating func append(_ data: Data) throws -> [Message] {
            buffer.append(data)
            var messages: [Message] = []
            var offset = buffer.startIndex
            while buffer.endIndex - offset >= 5 {
                guard let kind = Kind(rawValue: buffer[offset]) else { throw ParseError.badKind }
                let length = (1...4).reduce(0) { $0 << 8 | Int(buffer[offset + $1]) }
                guard length <= Wire.maxPayload else { throw ParseError.tooLarge }
                let start = offset + 5
                guard buffer.endIndex - start >= length else { break }
                messages.append(Message(kind: kind, payload: Data(buffer[start..<(start + length)])))
                offset = start + length
            }
            if offset != buffer.startIndex { buffer = Data(buffer[offset...]) }
            return messages
        }
    }
}

enum CaptureMode: String, Codable, CaseIterable {
    case subtitles, audio
}

struct CaptureConfig: Codable, Equatable {
    var mode: CaptureMode
}

/// 8-bit grayscale picture of the screen.
struct GrayFrame: Equatable {
    var width: Int
    var height: Int
    var orientation: UInt8  // CGImagePropertyOrientation raw value
    var pixels: Data        // width * height bytes, no padding

    func encoded() -> Data {
        var out = Data(capacity: 5 + pixels.count)
        out.append(contentsOf: [UInt8(width >> 8), UInt8(width & 255), UInt8(height >> 8), UInt8(height & 255), orientation])
        out.append(pixels)
        return out
    }

    init(width: Int, height: Int, orientation: UInt8, pixels: Data) {
        self.width = width
        self.height = height
        self.orientation = orientation
        self.pixels = pixels
    }

    init?(decoding data: Data) {
        guard data.count > 5 else { return nil }
        let b = [UInt8](data.prefix(5))
        width = Int(b[0]) << 8 | Int(b[1])
        height = Int(b[2]) << 8 | Int(b[3])
        orientation = b[4]
        pixels = Data(data.dropFirst(5))
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
    }
}
