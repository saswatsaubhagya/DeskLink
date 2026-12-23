import SwiftUI
import ScreenCaptureKit
import Network
import CoreImage.CIFilterBuiltins
import ApplicationServices

func addresses() -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var result = [String]()
    var cursor = head
    while let entry = cursor?.pointee {
        cursor = entry.ifa_next
        guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
              String(cString: entry.ifa_name).hasPrefix("en") else { continue }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
            result.append(String(cString: name))
        }
    }
    return result.sorted()
}

func qr(_ ticket: Ticket) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(ticket.encoded.utf8)
    guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return NSImage(cgImage: image, size: .zero)
}

@MainActor final class Host: ObservableObject {
    @Published var status = "Sharing is off"
    @Published var ticket: Ticket?
    @Published var active = false
    @Published var control = false
    @Published var address = addresses().first ?? ""
    private var listener: NWListener?
    private var link: Link?
    private var filter: SCContentFilter?
    private var config = SCStreamConfiguration()
    private var busy = false
    private var generation = UUID()
    private var displayID: CGDirectDisplayID = 0

    func start() {
        guard !active, !address.isEmpty else { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            status = "Allow Screen Recording in System Settings and reopen DeskLink."
            return
        }
        if control && !AXIsProcessTrusted() {
            status = "Allow Accessibility in System Settings, or disable control."
            return
        }
        active = true
        status = "Preparing display…"
        let id = generation
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard generation == id else { return }
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    stop("No main display found"); return
                }
                displayID = display.displayID
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                guard !own.isEmpty else { stop("Could not exclude host windows"); return }
                filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                config = SCStreamConfiguration()
                config.width = min(display.width, 1920)
                config.height = config.width * display.height / display.width
                config.showsCursor = true
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: .any)
                let server = try NWListener(using: parameters)
                listener = server
                server.stateUpdateHandler = { [weak self] state in
                    guard let self, self.generation == id else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener?.port else { self.stop("No port available"); return }
                        self.ticket = Ticket(host: self.address, port: port.rawValue, secret: Link.randomBytes())
                        self.status = "Scan within two minutes. Keep this code private."
                    case .failed(let error): self.stop(error.localizedDescription)
                    default: break
                    }
                }
                server.newConnectionHandler = { [weak self] connection in
                    guard let self, self.generation == id, self.link == nil, let ticket = self.ticket else {
                        connection.cancel(); return
                    }
                    self.accept(connection, ticket)
                }
                server.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
                    if self?.generation == id && self?.ticket != nil { self?.stop("Pairing expired") }
                }
            } catch { if generation == id { stop(error.localizedDescription) } }
        }
    }
    private func accept(_ connection: NWConnection, _ ticket: Ticket) {
        let session = Link(connection, secret: ticket.secret, host: true)
        link = session
        session.onClose = { [weak self] in self?.stop("Connection closed") }
        session.onData = { [weak self] bytes in
            guard let self, let action = try? JSONDecoder().decode(Action.self, from: bytes) else { return }
            if self.ticket != nil {
                guard action.kind == "frame" else { self.stop(); return }
                self.ticket = nil
                self.listener?.cancel()
                self.status = self.control ? "Sharing • Remote control enabled" : "Sharing • View only"
            }
            if action.kind == "frame" { self.frame() }
            else if self.control && AXIsProcessTrusted() { self.input(action) }
        }
        session.start()
    }
    private func frame() {
        guard !busy, let filter, let link else { return }
        busy = true
        let id = generation
        Task {
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard generation == id else { return }
                guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
                    stop("Image encoding failed"); return
                }
                busy = false
                link.send(data)
            } catch { if generation == id { stop(error.localizedDescription) } }
        }
    }
    func stop(_ message: String = "Sharing is off") {
        generation = UUID()
        listener?.cancel()
        listener = nil
        link?.onClose = {}
        link?.close()
        link = nil
        ticket = nil
        filter = nil
        busy = false
        active = false
        status = message
    }
    private func input(_ a: Action) {
        guard displayID == CGMainDisplayID(), let current = CGEvent(source: nil)?.location else { return }
        let rect = CGDisplayBounds(displayID)
        func move(_ point: CGPoint) {
            let p = CGPoint(x: max(rect.minX, min(rect.maxX - 1, point.x)),
                            y: max(rect.minY, min(rect.maxY - 1, point.y)))
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        switch a.kind {
        case "move": move(CGPoint(x: current.x + a.x, y: current.y + a.y))
        case "click", "right":
            let left = a.kind == "click"
            for type: CGEventType in [left ? .leftMouseDown : .rightMouseDown, left ? .leftMouseUp : .rightMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: current, mouseButton: left ? .left : .right)?.post(tap: .cghidEventTap)
            }
        case "scroll":
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: Int32(max(-500, min(500, a.y))), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        case "text", "return", "delete":
            let code: CGKeyCode = a.kind == "return" ? 36 : (a.kind == "delete" ? 51 : 0)
            for char in (a.kind == "text" ? a.text : " ") {
                let units = Array(String(char).utf16)
                guard units.count <= 20 else { continue }
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                    if a.kind == "text" { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
                    event?.post(tap: .cghidEventTap)
                }
            }
        default: break
        }
    }
}

@main struct DeskHost: App {
    @StateObject private var host = Host()
    var body: some Scene {
        Window("DeskLink", id: "host") {
            VStack(spacing: 18) {
                Image(systemName: "display.and.arrow.down").font(.largeTitle).foregroundStyle(.teal)
                Text("DeskLink").font(.largeTitle.bold())
                Text(host.status).multilineTextAlignment(.center)
                if let ticket = host.ticket, let image = qr(ticket) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 230, height: 230).padding(20).background(.white)
                }
                if host.active {
                    Button("Stop sharing", role: .destructive) { host.stop() }
                } else {
                    Picker("Network address", selection: $host.address) {
                        ForEach(addresses(), id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Allow mouse and keyboard control", isOn: $host.control)
                    Button("Share main display") { host.start() }.disabled(host.address.isEmpty).buttonStyle(.borderedProminent)
                    Button("Open Accessibility settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }.padding(32).frame(width: 410).onDisappear { host.stop() }
        }.windowResizability(.contentSize)
    }
}
