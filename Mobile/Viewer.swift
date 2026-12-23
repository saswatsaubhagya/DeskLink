import SwiftUI
import Network
import VisionKit
import AVFoundation

@MainActor final class Viewer: ObservableObject {
    @Published var image: UIImage?
    @Published var status = "Start sharing on your Mac, then scan its QR code."
    @Published var connected = false
    private var link: Link?

    func connect(_ code: String) {
        guard !connected, let t = Ticket.parse(code), let port = NWEndpoint.Port(rawValue: t.port) else {
            status = "Scan a valid DeskLink code."; return
        }
        connected = true
        status = "Connecting to \(t.host)…"
        let session = Link(NWConnection(host: NWEndpoint.Host(t.host), port: port, using: .tcp),
                           secret: t.secret, host: false)
        link = session
        session.onReady = { [weak self] in self?.send(Action(kind: "frame")) }
        session.onClose = { [weak self] in self?.stop("Connection closed. Start sharing again on your Mac.") }
        session.onData = { [weak self] data in
            guard let self, let frame = UIImage(data: data) else { return }
            self.image = frame
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak session] in
                if let session, self?.link === session { self?.send(Action(kind: "frame")) }
            }
        }
        session.start()
    }
    func send(_ action: Action) {
        if let data = try? JSONEncoder().encode(action), data.count < 16000 { link?.send(data) }
    }
    func stop(_ message: String = "Disconnected") {
        link?.onClose = {}
        link?.close()
        link = nil
        connected = false
        image = nil
        status = message
    }
}

struct Scanner: UIViewControllerRepresentable {
    let result: (String?) -> Void
    func makeCoordinator() -> Delegate { Delegate(result) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        vc.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try vc.startScanning() } catch { result(nil) }
        }
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Delegate) { vc.stopScanning() }
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        var done: ((String?) -> Void)?
        init(_ done: @escaping (String?) -> Void) { self.done = done }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let code = barcode.payloadStringValue, Ticket.parse(code) != nil {
                    dataScanner.stopScanning()
                    done?(code)
                    done = nil
                    break
                }
            }
        }
    }
}

struct Pad: UIViewRepresentable {
    let send: (Action) -> Void
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isMultipleTouchEnabled = true
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Gestures.pan(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Gestures.tap(_:)))
        tap.require(toFail: pan)
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(tap)
        return v
    }
    func updateUIView(_ view: UIView, context: Context) {}
    func makeCoordinator() -> Gestures { Gestures(send) }
    final class Gestures: NSObject {
        let send: (Action) -> Void
        init(_ send: @escaping (Action) -> Void) { self.send = send }
        @objc func tap(_ gesture: UITapGestureRecognizer) { send(Action(kind: "click")) }
        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .changed else { return }
            let d = gesture.translation(in: gesture.view)
            gesture.setTranslation(.zero, in: gesture.view)
            send(gesture.numberOfTouches > 1 ? Action(kind: "scroll", y: d.y * 2)
                 : Action(kind: "move", x: d.x * 2, y: d.y * 2))
        }
    }
}

struct Remote: View {
    @StateObject private var viewer = Viewer()
    @State private var scanning = false
    @State private var text = ""
    @Environment(\.scenePhase) var phase
    func submit() {
        guard !text.isEmpty, text.utf8.count <= 2000 else { return }
        viewer.send(Action(kind: "text", text: text))
        text = ""
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("DeskLink", systemImage: "display").font(.title2.bold())
                Spacer()
                if viewer.connected { Button("Disconnect", role: .destructive) { viewer.stop() } }
            }
            if let image = viewer.image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: .infinity)
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.09))
                    Text("Tap to click • Two fingers to scroll").font(.caption).foregroundStyle(.secondary)
                    Pad(send: viewer.send)
                }.frame(minHeight: 65, idealHeight: 180, maxHeight: 230)
                HStack {
                    Button("Right click") { viewer.send(Action(kind: "right")) }
                    Button("Delete") { viewer.send(Action(kind: "delete")) }
                    Button("Return") { viewer.send(Action(kind: "return")) }
                }.buttonStyle(.bordered)
                HStack {
                    TextField("Type on Mac", text: $text).textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).onSubmit(submit)
                    Button("Send", action: submit).disabled(text.isEmpty || text.utf8.count > 2000)
                }
            } else {
                Spacer()
                Image(systemName: "qrcode.viewfinder").font(.system(size: 80)).foregroundStyle(.mint)
                Text(viewer.status).multilineTextAlignment(.center)
                if viewer.connected { ProgressView() } else {
                    Button("Scan Mac code") {
                        Task {
                            guard await AVCaptureDevice.requestAccess(for: .video),
                                  DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
                                viewer.status = "Camera unavailable. Check camera access and device support."
                                return
                            }
                            scanning = true
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                Spacer()
            }
        }.padding().background(Color(white: 0.055).ignoresSafeArea()).preferredColorScheme(.dark).tint(.mint)
        .sheet(isPresented: $scanning) {
            Scanner { code in
                scanning = false
                if let code { viewer.connect(code) } else { viewer.status = "Camera unavailable" }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .background { scanning = false; viewer.stop() }
        }
        .onChange(of: viewer.connected) { _, value in if !value { text = "" } }
    }
}
@main struct DeskMobile: App {
    var body: some Scene { WindowGroup { Remote() } }
}
