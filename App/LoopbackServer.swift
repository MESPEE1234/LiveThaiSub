import Foundation
import Network

/// Receives screen frames and audio from the broadcast extension on 127.0.0.1 only.
final class LoopbackServer {
    var onConnected: (@Sendable (Bool) -> Void)?   // called on the main queue
    var onFrame: (@Sendable (GrayFrame) -> Void)?  // called on the server queue
    var onAudio: (@Sendable (Data) -> Void)?       // called on the server queue
    var onError: (@Sendable (String) -> Void)?     // called on the main queue

    private let queue = DispatchQueue(label: "loopback-server")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var parser = Wire.Parser()
    private var greeted = false
    private var config = CaptureConfig(mode: .subtitles)

    func start() { queue.async { self.listen() } }

    func setConfig(_ new: CaptureConfig) {
        queue.async {
            self.config = new
            if self.greeted { self.sendConfig() }
        }
    }

    func requestNextFrame() {
        queue.async { self.connection?.send(content: Wire.encode(.ack), completion: .contentProcessed { _ in }) }
    }

    private func listen() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Wire.port)!)
        do {
            let l = try NWListener(using: parameters)
            l.newConnectionHandler = { [weak self] in self?.accept($0) }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, l === self.listener, case .failed(let error) = state else { return }
                self.listener = nil
                l.cancel()
                DispatchQueue.main.async { self.onError?("ช่องรับภาพ: \(error.localizedDescription)") }
                self.queue.asyncAfter(deadline: .now() + 1) { self.listen() }
            }
            listener = l
            l.start(queue: queue)
        } catch {
            DispatchQueue.main.async { self.onError?("ช่องรับภาพ: \(error.localizedDescription)") }
        }
    }

    private func accept(_ c: NWConnection) {
        connection?.cancel()
        connection = c
        parser = Wire.Parser()
        greeted = false
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            if case .failed = state { self.drop(c) }
        }
        c.start(queue: queue)
        receive(c)
    }

    private func drop(_ c: NWConnection) {
        c.cancel()
        guard c === connection else { return }
        connection = nil
        greeted = false
        DispatchQueue.main.async { self.onConnected?(false) }
    }

    private func sendConfig() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        connection?.send(content: Wire.encode(.config, data), completion: .contentProcessed { _ in })
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            if let data {
                guard let messages = try? self.parser.append(data) else { return self.drop(c) }
                for message in messages {
                    if !self.greeted {
                        guard message.kind == .hello, message.payload == Wire.magic else { return self.drop(c) }
                        self.greeted = true
                        self.sendConfig()
                        DispatchQueue.main.async { self.onConnected?(true) }
                        continue
                    }
                    switch message.kind {
                    case .frame:
                        if let frame = GrayFrame(decoding: message.payload) { self.onFrame?(frame) } else { self.requestNextFrame() }
                    case .audio: self.onAudio?(message.payload)
                    default: break
                    }
                }
            }
            if done || error != nil { self.drop(c) } else { self.receive(c) }
        }
    }
}
