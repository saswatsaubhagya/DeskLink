# DeskLink • 0.2

A prototype for sharing your Mac’s main display with one iPhone or iPad on a trusted LAN. Requires macOS 14+, Xcode 16+ and an iOS/iPadOS 17+ device supporting VisionKit DataScanner. No cloud account or third-party package dependencies.

## First run

1. On the Mac, open DeskLink.xcodeproj. Select each target under Signing & Capabilities. Choose your development team and unique bundle identifiers. The included IDs are placeholders.
2. Run DeskHost on My Mac. Pick the address reachable from the phone. Use the same router for both devices. Start with view only.
3. Click Share main display. Grant Screen Recording under System Settings → Privacy & Security, quit the host and run it again. Allow local networking and incoming connections if prompted. For mouse and keyboard control, add the built DeskHost.app to Accessibility and enable the checkbox before sharing.
4. Run DeskMobile on a physical iPhone or iPad. Allow Camera and Local Network. Scan the QR shown by DeskHost within two minutes. If pairing times out, stop and restart sharing to issue another code.
5. Pinch the preview to zoom up to 5× and drag to pan. Double-tap to zoom in or reset. Slide one finger on the pad below the preview to move the pointer. Tap to click, scroll with two fingers, or use Right click. Use Send for text and Return for a separate keystroke. Test in a blank TextEdit document. View-only mode ignores all input.
6. Stop sharing on the Mac or disconnect on mobile. A new session requires a new scan.

## Verification

Run `bash verify.sh` from this directory on a Mac with full Xcode selected. It tests ticket parsing, loopback message delivery and mismatched keys, then builds both targets without signing. It does not test permissions or physical devices.

For device testing, confirm the host window is excluded, zoom in on text and verify that the zoom survives frame updates, rotate to reset the viewport, verify that view-only blocks clicks, repeat with control enabled, and check that disconnecting clears the viewer. If the connection fails, check the LAN address, firewall, Wi-Fi client isolation and Local Network permissions.

## Limits

ScreenCaptureKit takes one screenshot per request at up to 1920 pixels wide. The viewer waits 50 ms after each reply before requesting another. JPEG encoding runs on the main thread. Actual frame rate depends on capture, encoding and LAN speed. This is for functional testing. Continuous video, audio, remote unlock, multiple displays, drag gestures, persistent pairing and internet access are outside this build.

The QR contains a temporary secret. Anyone who scans it can take the session, including control when enabled. Keep it private. The host uses a TCP listener on the selected interface, with CryptoKit HKDF and ChaChaPoly for authenticated records. This protocol has not been independently reviewed. Use only on a trusted LAN, avoid sensitive content and never forward the port. Each peer closes after 15 seconds without an authenticated incoming message. The host is unsandboxed for local development.
