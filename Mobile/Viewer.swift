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

// Keep the scroll view alive between frames so the user's viewport stays put.
struct DesktopPreview: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> CanvasView { CanvasView(frame: .zero) }

    func updateUIView(_ view: CanvasView, context: Context) {
        view.display(image)
    }

    final class CanvasView: UIScrollView, UIScrollViewDelegate {
        private let screen = UIImageView()
        private var viewport = CGSize.zero
        private var source = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            minimumZoomScale = 1
            maximumZoomScale = 5
            contentInsetAdjustmentBehavior = .never
            backgroundColor = .black
            delegate = self
            screen.contentMode = .scaleAspectFit
            addSubview(screen)
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError("Use init()") }

        func display(_ frame: UIImage) {
            screen.image = frame
            if source != frame.size {
                source = frame.size
                viewport = .zero
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard viewport != bounds.size, bounds.width > 0, bounds.height > 0,
                  source.width > 0, source.height > 0 else { return }
            viewport = bounds.size
            setZoomScale(1, animated: false)
            let scale = min(viewport.width / source.width, viewport.height / source.height)
            screen.frame = CGRect(x: 0, y: 0, width: source.width * scale, height: source.height * scale)
            contentSize = screen.frame.size
            centerImage()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        private func centerImage() {
            let x = max(0, (bounds.width - screen.frame.width) / 2)
            let y = max(0, (bounds.height - screen.frame.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { screen }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }

        @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: screen)
                let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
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
                DesktopPreview(image: image).frame(maxWidth: .infinity, maxHeight: .infinity)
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
