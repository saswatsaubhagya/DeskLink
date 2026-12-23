import Foundation
import Network
import CryptoKit

struct Ticket: Codable {
    let host: String
    let port: UInt16
    let secret: Data
    var encoded: String { (try? JSONEncoder().encode(self).base64EncodedString()) ?? "" }
    static func parse(_ code: String) -> Ticket? {
        guard let bytes = Data(base64Encoded: code),
              let t = try? JSONDecoder().decode(Ticket.self, from: bytes),
              t.secret.count == 32, t.port > 0, IPv4Address(t.host) != nil else { return nil }
        return t
    }
}

struct Action: Codable {
    var kind: String
    var x: Double = 0
    var y: Double = 0
    var text: String = ""
}

// All connection state is confined to the main queue.
// Fresh challenges on both ends bind records to this TCP connection.
final class Link {
    let socket: NWConnection
    let host: Bool
    private let secret: SymmetricKey
    private let challenge = Link.randomBytes()
    private var tx: SymmetricKey?
    private var rx: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var closed = false
    private var lastRecord = DispatchTime.now()
    var onReady: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClose: () -> Void = {}

    static func randomBytes() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    init(_ socket: NWConnection, secret: Data, host: Bool) {
        self.socket = socket
        self.host = host
        self.secret = SymmetricKey(data: secret)
    }
    func start() {
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                guard self.tx == nil else { return }
                self.write(self.challenge)
                self.read(32) { [weak self] peer in self?.derive(peer) }
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        socket.start(queue: .main)
        lastRecord = .now()
        checkActivity()
    }
    private func checkActivity() {
        let deadline = lastRecord + .seconds(15)
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, !self.closed else { return }
            if DispatchTime.now() >= self.lastRecord + .seconds(15) {
                self.close()
            } else {
                self.checkActivity()
            }
        }
    }
    private func derive(_ peer: Data) {
        let salt = host ? challenge + peer : peer + challenge
        func key(_ direction: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt,
                info: Data(("DeskLink/1/" + direction).utf8), outputByteCount: 32)
        }
        tx = key(host ? "screen" : "input")
        rx = key(host ? "input" : "screen")
        next()
        onReady()
    }
    private func write(_ bytes: Data) {
        socket.send(content: bytes, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }
    private func read(_ count: Int, _ callback: @escaping (Data) -> Void) {
        socket.receive(minimumIncompleteLength: count, maximumLength: count) {
            [weak self] data, _, _, error in
            guard let self, !self.closed else { return }
            guard error == nil, let data, data.count == count else { self.close(); return }
            callback(data)
        }
    }
    private func number<T: FixedWidthInteger>(_ n: T) -> Data {
        withUnsafeBytes(of: n.bigEndian) { Data($0) }
    }
    func send(_ data: Data) {
        guard !closed, let tx else { return }
        do {
            let box = try ChaChaPoly.seal(data, using: tx, authenticating: number(sent))
            sent += 1
            write(number(UInt32(box.combined.count)) + box.combined)
        } catch { close() }
    }
    private func next() {
        read(4) { [weak self] header in
            guard let self else { return }
            let length = header.reduce(0) { $0 * 256 + Int($1) }
            guard (28...(self.host ? 16384 : 8000000)).contains(length) else {
                self.close(); return
            }
            self.read(length) { [weak self] bytes in
                guard let self, let rx = self.rx else { return }
                do {
                    let box = try ChaChaPoly.SealedBox(combined: bytes)
                    let data = try ChaChaPoly.open(box, using: rx, authenticating: self.number(self.received))
                    self.lastRecord = .now()
                    self.received += 1
                    self.onData(data)
                    if !self.closed { self.next() }
                } catch { self.close() }
            }
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        socket.cancel()
        onClose()
    }
}
