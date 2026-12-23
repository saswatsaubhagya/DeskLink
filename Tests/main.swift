import Foundation
import Network

let secret = Link.randomBytes()
let sample = Ticket(host: "127.0.0.1", port: 4567, secret: secret)
precondition(Ticket.parse(sample.encoded)?.secret == secret)
precondition(Ticket.parse("invalid") == nil)
precondition(Ticket.parse(Ticket(host: "127.0.0.1", port: 0, secret: secret).encoded) == nil)
let wrong = CommandLine.arguments.contains("--wrong-key")
let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let server = try NWListener(using: parameters)
var client: Link?
var host: Link?
let payload = Data(repeating: 42, count: 250000)
var count = 0
server.newConnectionHandler = { socket in
    let link = Link(socket, secret: secret, host: true)
    host = link
    link.onData = { data in
        precondition(!wrong && data == Data("frame".utf8))
        host?.send(payload)
    }
    link.onClose = {
        if wrong && client != nil { print("PASS mismatched secrets rejected"); exit(0) }
        exit(1)
    }
    link.start()
}
server.stateUpdateHandler = { state in
    if case .failed(let error) = state { fatalError(error.localizedDescription) }
    guard case .ready = state, let port = server.port else { return }
    let link = Link(NWConnection(host: "127.0.0.1", port: port, using: .tcp),
                    secret: wrong ? Link.randomBytes() : secret, host: false)
    client = link
    link.onReady = {
        for _ in 0..<3 { client?.send(Data("frame".utf8)) }
    }
    link.onData = { data in
        precondition(data == payload && !wrong)
        count += 1
        if count == 3 { print("PASS ticket and bidirectional messages"); exit(0) }
    }
    link.start()
}
server.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + 10) { fatalError("Timed out") }
dispatchMain()
