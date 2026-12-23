#if DEBUG
import AppKit
import MarikaCore

extension DebugDriver {
    static func testRemoteSpace(_ model: AppModel) async throws {
        let scope = "fixture-" + UUID().uuidString
        let identityAccount = "remote-space-tls-" + scope
        let host = RemoteSpaceHost(identityAccount: identityAccount)
        let client = RemoteSpaces(scope: scope)
        defer {
            host.stop()
            Keychain.write(nil, account: identityAccount)
            Keychain.write(nil, account: "remote-space-connections-" + scope)
        }
        let usesSystemCapture = CGPreflightScreenCaptureAccess()
        log("Remote Space capture: \(usesSystemCapture ? "ScreenCaptureKit" : "fixture frames")")
        if !usesSystemCapture {
            guard let renderer = CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw DriverError("Couldn’t prepare fixture frame")
            }
            renderer.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.3, alpha: 1))
            renderer.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
            host.fixtureImage = renderer.makeImage()
        }
        let space = model.selectedSpace
        try await host.start(space: space, from: model, address: "127.0.0.1", relay: nil)
        host.showWindow()
        guard let pairing = host.pairing, let endpoint = URL(string: pairing.endpoint) else {
            throw DriverError("Pairing did not start")
        }
        let anonymous = PocketDirectClient(endpoint: endpoint, fingerprint: pairing.fingerprint)
        defer { anonymous.close() }
        do {
            _ = try await anonymous.call(PocketRequest("remoteSpaceFrame"))
            throw DriverError("Unauthenticated client received a frame")
        } catch is PocketRelayError {}
        let link = try RemoteSpacePairingLink.link(for: pairing)
        let connected = try await client.connect(link.absoluteString)
        guard host.pairing == nil, connected.name == space.name else { throw DriverError("Pairing did not bind the Space") }
        do {
            _ = try await client.connect(link.absoluteString)
            throw DriverError("Pairing link was accepted twice")
        } catch is PocketRelayError {}
        let state = RemoteSpaces(scope: scope)
        state.load()
        guard state.connections.first?.id == connected.id else { throw DriverError("Connection was not restored from Keychain") }

        let transport = try RemoteSpaceTransport(endpoint: connected.connection.endpoint,
                                                 fingerprint: connected.connection.fingerprint, relay: nil)
        func frame(after previous: UUID? = nil, input: [RemoteSpaceInput] = []) async throws -> RemoteSpaceFrame {
            var request = PocketRequest("remoteSpaceFrame")
            request.token = connected.connection.token
            request.remoteFrameID = previous
            request.remoteInput = input
            let response = try await transport.call(request)
            guard let frame = response.remoteFrame, frame.width > 0, frame.height > 0, !frame.jpeg.isEmpty else {
                throw DriverError("The viewer did not receive a frame")
            }
            return frame
        }

        func settledFrame() async throws -> RemoteSpaceFrame {
            for _ in 0..<5 {
                do { return try await frame() }
                catch let error as PocketRelayError where error.message.contains("shared window changed") {
                    try await pause(0.2)
                }
            }
            return try await frame()
        }

        guard let hostedModel = model.windows.models.first(where: { $0.hostedSpaceID == space.id }),
              let hostWindow = model.windows.window(for: hostedModel.windowID) else {
            throw DriverError("Dedicated host window was not attached")
        }
        if let other = model.workspace.spaces.first(where: { $0.id != space.id }) {
            hostedModel.selectSpace(other.id)
            guard hostedModel.selectedSpace.id == space.id else { throw DriverError("Shared window could switch Spaces") }
        }
        let controller = try await current(hostedModel)
        controller.draft = ""
        try await pause(0.75)
        hostWindow.contentView?.layoutSubtreeIfNeeded()
        guard let root = hostWindow.contentView, let contextButton = marker(in: root, named: "composer-context") else {
            throw DriverError("Couldn’t find the shared composer")
        }
        let source = try await settledFrame()
        log("Remote Space frame delivered")
        let point = contextButton.convert(NSPoint(x: contextButton.bounds.midX, y: contextButton.bounds.midY), to: nil)
        var press = RemoteSpaceInput(.leftDown)
        press.x = Double(point.x / hostWindow.frame.width)
        press.y = 1.0 - Double(point.y / hostWindow.frame.height)
        press.clickCount = 1
        var release = RemoteSpaceInput(.leftUp)
        release.x = press.x; release.y = press.y; release.clickCount = 1
        _ = try await frame(after: source.id, input: [press, release])
        log("Remote Space pointer sent")
        try await pause(0.3)
        let open = NSApp.windows.contains { $0.isVisible && $0.contentView.flatMap { marker(in: $0, named: "composer-context-preview") } != nil }
        guard open else { throw DriverError("Remote mouse input did not open Context") }

        var escape = RemoteSpaceInput(.keyDown)
        escape.keyCode = 53; escape.characters = "\u{1b}"; escape.unmodifiedCharacters = "\u{1b}"
        let beforeEscape = try await settledFrame()
        _ = try await frame(after: beforeEscape.id, input: [escape])
        try await pause(0.3)
        guard let field = textViews(in: root).first(where: { $0 is PromptTextView }) else {
            throw DriverError("Remote draft field was unavailable")
        }
        hostWindow.makeFirstResponder(field)
        var key = RemoteSpaceInput(.keyDown)
        key.keyCode = 7; key.characters = "x"; key.unmodifiedCharacters = "x"
        let beforeKey = try await settledFrame()
        _ = try await frame(after: beforeKey.id, input: [key])
        _ = try await frame(after: beforeKey.id, input: [key])
        guard controller.draft == "x" else { throw DriverError("Remote key delivery or stale frame protection failed") }

        host.stop()
        do {
            _ = try await frame()
            throw DriverError("A revoked connection still received frames")
        } catch is URLError {} catch is PocketRelayError {}
        await transport.close()
        log("Remote Space passed: one-time pairing, pinned TLS, input, scope and revocation (\(usesSystemCapture ? "ScreenCaptureKit" : "fixture frames"))")
    }
}
#endif
