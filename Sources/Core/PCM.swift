import Foundation

struct PCMFormat: Equatable {
    var sampleRate: Double
    var channels: Int
    var bitsPerSample: Int
    var isFloat: Bool
    var isBigEndian: Bool
    var isInterleaved: Bool
}

/// Converts whatever ReplayKit delivers (often big-endian stereo Int16) to 16 kHz mono Int16 LE.
final class PCMDownsampler {
    static let outputRate = 16_000.0
    private var format: PCMFormat?
    private var phase = 0.0
    private var sum = 0.0
    private var count = 0.0

    func process(_ input: Data, format f: PCMFormat) -> Data {
        if f != format { format = f; phase = 0; sum = 0; count = 0 }
        let width = f.bitsPerSample / 8
        guard f.channels > 0, f.sampleRate >= Self.outputRate,
              (f.isFloat && width == 4) || (!f.isFloat && (width == 2 || width == 4)) else { return Data() }
        let frames = input.count / (width * f.channels)
        var out = Data(capacity: Int(Double(frames) * Self.outputRate / f.sampleRate) * 2 + 4)

        input.withUnsafeBytes { raw in
            for i in 0..<frames {
                var mixed = 0.0
                for c in 0..<f.channels {
                    let index = f.isInterleaved ? i * f.channels + c : c * frames + i
                    mixed += Self.sample(raw, index * width, f)
                }
                sum += mixed / Double(f.channels)
                count += 1
                phase += Self.outputRate
                if phase >= f.sampleRate {
                    phase -= f.sampleRate
                    let v = Int16(max(-1, min(1, sum / count)) * 32767)
                    let u = UInt16(bitPattern: v)
                    out.append(UInt8(u & 255))
                    out.append(UInt8(u >> 8))
                    sum = 0
                    count = 0
                }
            }
        }
        return out
    }

    private static func sample(_ raw: UnsafeRawBufferPointer, _ at: Int, _ f: PCMFormat) -> Double {
        if f.bitsPerSample == 16 {
            let u = raw.loadUnaligned(fromByteOffset: at, as: UInt16.self)
            let v = Int16(bitPattern: f.isBigEndian ? UInt16(bigEndian: u) : UInt16(littleEndian: u))
            return Double(v) / 32768
        }
        let u = raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)
        let bits = f.isBigEndian ? UInt32(bigEndian: u) : UInt32(littleEndian: u)
        if f.isFloat {
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : 0
        }
        return Double(Int32(bitPattern: bits)) / 2147483648
    }

    static func floats(from data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            (0..<(data.count / 2)).map {
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768
            }
        }
    }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
}
