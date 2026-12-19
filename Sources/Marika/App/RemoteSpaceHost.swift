import AppKit
import ImageIO
import MarikaCore
import Observation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class RemoteSpaceHost: NSObject, NSWindowDelegate {
    private(set) var spaceID: UUID?
    private(set) var pairing: PocketPairing?
    private(set) var deviceName: String?
    private(set) var starting = false
    private(set) var usingRelay = false

    @ObservationIgnored private var security = PocketSecurity()
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var windowModel: AppModel?
    @ObservationIgnored private var server: PocketServer?
    @ObservationIgnored private var relayHost: PocketRelayHost?
    @ObservationIgnored private var pairHost: PocketRelayHost?
    @ObservationIgnored private var privateRelay: PocketRelayConfiguration?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var surface: SCContentFilter?
    @ObservationIgnored private var capturing = false
    @ObservationIgnored private var lastFrame: (id: UUID, size: CGSize, time: ContinuousClock.Instant)?
    private let identityAccount: String

    #if DEBUG
    @ObservationIgnored var fixtureImage: CGImage?
    #endif

    init(identityAccount: String = "remote-space-tls") {
        self.identityAccount = identityAccount
        super.init()
    }

    func start(space: ProjectSpace, from model: AppModel, address: String?, relay: PocketRelayConfiguration?) async throws {
        guard !starting, spaceID == nil else { throw AgentError.launchFailed("Stop the current Remote Space share first.") }
        guard model.hostedSpaceID == nil, model.workspace.spaces.contains(where: { $0.id == space.id }) else {
            throw AgentError.launchFailed("Choose a local Space to share.")
        }
        starting = true
        let version = generation
        defer { if generation == version { starting = false } }
        do {
            try requestCaptureAccess()
            let content = AppModel(window: model, spaceID: space.id, hostedSpaceID: space.id)
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
                                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.tabbingMode = .disallowed
            host.title = space.name + " · Remote Space"
            host.contentMinSize = NSSize(width: 900, height: 600)
            host.contentView = NSHostingView(rootView: WorkspaceWindowContent(model: content))
            host.delegate = self
            host.center()
            windowModel = content
            window = host
            spaceID = space.id
            host.orderBack(nil)

            let code = try security.beginPairing()
            if let relay {
                usingRelay = true
                let temporary = try newRoom(like: relay)
                privateRelay = try newRoom(like: relay)
                let listener = try PocketRelayHost(configuration: temporary) { [weak self] request in
                    guard request.operation == "pair", let self else { return PocketResponse(error: "This channel only accepts pairing.") }
                    return await self.handle(request, generation: version)
                }
                pairHost = listener
                await listener.start()
                guard generation == version else { await listener.stop(); throw CancellationError() }
                pairing = PocketPairing(endpoint: temporary.url, fingerprint: "", code: code,
                                        expiresAt: security.expiresAt, sessionID: nil, relay: temporary)
            } else {
                guard let address else { throw AgentError.launchFailed("Connect the host to a private local network.") }
                let identity = try await PocketIdentity.loadOrCreate(environment: model.toolEnvironment, account: identityAccount)
                guard generation == version else { throw CancellationError() }
                let listener = try PocketServer(host: address, identity: identity, port: 0) { [weak self] request in
                    guard let self else { return PocketResponse(error: "The host is offline.") }
                    return await self.handle(request, generation: version)
                }
                server = listener
                let endpoint = try await listener.start()
                guard generation == version else { listener.stop(); throw CancellationError() }
                pairing = PocketPairing(endpoint: endpoint, fingerprint: identity.fingerprint, code: code,
                                        expiresAt: security.expiresAt, sessionID: nil)
            }
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self, self.generation == version, self.deviceName == nil else { return }
                self.stop()
            }
        } catch {
            if generation == version { stop() }
            throw error
        }
    }

    private func requestCaptureAccess() throws {
        #if DEBUG
        if fixtureImage != nil { return }
        #endif
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw AgentError.launchFailed("Allow Marika in System Settings → Privacy & Security → Screen & System Audio Recording, then try sharing again.")
        }
    }

    func stop() {
        generation = UUID()
        expiry?.cancel(); expiry = nil
        security.revoke()
        pairing = nil; deviceName = nil; spaceID = nil; starting = false; usingRelay = false
        surface = nil; lastFrame = nil; capturing = false
        server?.stop(); server = nil
        let active = relayHost, bootstrap = pairHost
        relayHost = nil; pairHost = nil; privateRelay = nil
        Task { await active?.stop(); await bootstrap?.stop() }
        let old = window
        window = nil; windowModel = nil
        old?.delegate = nil
        old?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        stop()
    }

    func showWindow() { window?.makeKeyAndOrderFront(nil) }

    private func newRoom(like configuration: PocketRelayConfiguration) throws -> PocketRelayConfiguration {
        var result = configuration
        result.roomID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard let key = Data(base64Encoded: try PocketSecurity.randomToken()) else { throw URLError(.cannotCreateFile) }
        result.encryptionKey = key
        try result.validate()
        return result
    }

    private func handle(_ request: PocketRequest, generation version: UUID) async -> PocketResponse {
        guard generation == version, let model = windowModel, let id = spaceID,
              model.selectedSpace.id == id, !model.isShuttingDown else {
            return PocketResponse(error: "This Remote Space is offline.")
        }
        do {
            if request.operation == "pair" {
                guard pairing != nil, let code = request.code else { throw URLError(.userAuthenticationRequired) }
                let token = try security.pair(code: code)
                pairing = nil
                expiry?.cancel(); expiry = nil
                deviceName = String((request.deviceName ?? "Mac").prefix(80))
                if let configuration = privateRelay {
                    let host = try PocketRelayHost(configuration: configuration) { [weak self] request in
                        guard let self, request.operation != "pair" else { return PocketResponse(error: "Use the pairing link on the host.") }
                        return await self.handle(request, generation: version)
                    }
                    relayHost = host
                    await host.start()
                    guard generation == version else { await host.stop(); throw CancellationError() }
                    // Give the pairing reply time to leave the temporary channel before closing it.
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard let self, self.generation == version else { return }
                        await self.pairHost?.stop()
                        self.pairHost = nil
                    }
                }
                var response = PocketResponse()
                response.token = token
                response.relay = privateRelay
                response.remoteSpaceName = model.selectedSpace.name
                return response
            }
            guard request.operation == "remoteSpaceFrame", security.authorizes(request.token) else {
                throw AgentError.launchFailed("The host has ended sharing. Pair again to reconnect.")
            }
            guard !capturing, let window, window.isVisible, !window.isMiniaturized else {
                throw AgentError.launchFailed("Open the shared Marika window on the host Mac.")
            }
            capturing = true
            defer { if generation == version { capturing = false } }
            if let events = request.remoteInput, !events.isEmpty {
                let previous = lastFrame
                lastFrame = nil
                if let previous, previous.id == request.remoteFrameID, previous.size == window.frame.size,
                   previous.time.duration(to: .now) < .seconds(4),
                   events.count <= RemoteSpaceInput.maximumBatchSize, events.allSatisfy(\.isValid) {
                    var queuedPointer = false
                    for input in events {
                        guard generation == version, self.window === window else { throw CancellationError() }
                        if queuedPointer, input.kind == .keyDown || input.kind == .keyUp || input.kind == .scroll {
                            try await Task.sleep(for: .milliseconds(16))
                            guard generation == version, self.window === window else { throw CancellationError() }
                            queuedPointer = false
                        }
                        RemoteSpaceWindowInput.deliver(input, to: window)
                        if input.kind == .leftUp || input.kind == .rightUp { queuedPointer = true }
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let size = window.frame.size
            let image = try await capture(window: window)
            let jpeg = try await Task.detached(priority: .userInitiated) { try Self.jpeg(image) }.value
            guard generation == version, self.window === window, model.selectedSpace.id == id else {
                throw AgentError.launchFailed("The shared Space is offline.")
            }
            guard window.isVisible, !window.isMiniaturized else {
                throw AgentError.launchFailed("Open the shared Marika window on the host Mac.")
            }
            guard window.frame.size == size else {
                throw AgentError.launchFailed("The shared window changed size. Reconnecting…")
            }
            let frame = RemoteSpaceFrame(jpeg: jpeg, width: image.width, height: image.height)
            lastFrame = (frame.id, size, .now)
            var response = PocketResponse()
            response.remoteFrame = frame
            return response
        } catch {
            return PocketResponse(error: error is CancellationError ? "The shared window changed. Reconnecting…" : error.localizedDescription)
        }
    }

    private func capture(window: NSWindow) async throws -> CGImage {
        guard self.window === window else { throw CancellationError() }
        #if DEBUG
        if let fixtureImage { return fixtureImage }
        #endif
        let filter: SCContentFilter
        if let surface { filter = surface }
        else {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard self.window === window else { throw CancellationError() }
            guard let source = content.windows.first(where: {
                Int($0.windowID) == window.windowNumber && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            }) else {
                throw AgentError.launchFailed("Marika couldn’t capture the shared window. Bring it to the front on the host Mac.")
            }
            filter = SCContentFilter(desktopIndependentWindow: source)
            surface = filter
        }
        let size = window.frame.size
        let scale = min(1.5, 1680 / max(size.width, size.height))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(size.width * scale))
        configuration.height = max(1, Int(size.height * scale))
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.includeChildWindows = true
        do { return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
        catch {
            if self.window === window { surface = nil }
            throw error
        }
    }

    private nonisolated static func jpeg(_ image: CGImage) throws -> Data {
        for quality in [0.68, 0.44, 0.24] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length <= RemoteSpaceFrame.maximumImageBytes { return data as Data }
        }
        throw URLError(.dataLengthExceedsMaximum)
    }
}

@MainActor
private enum RemoteSpaceWindowInput {
    static func deliver(_ input: RemoteSpaceInput, to window: NSWindow) {
        guard window.isVisible, !window.isMiniaturized else { return }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(input.modifiers))
        let time = ProcessInfo.processInfo.systemUptime
        if let keyCode = input.keyCode, input.kind == .keyDown || input.kind == .keyUp {
            // Dispatch keys only to the responder of this window or its own sheet.
            let target = window.attachedSheet ?? window
            guard let responder = target.firstResponder,
                  let event = NSEvent.keyEvent(with: input.kind == .keyDown ? .keyDown : .keyUp,
                    location: .zero, modifierFlags: flags, timestamp: time, windowNumber: target.windowNumber,
                    context: nil, characters: input.characters ?? "", charactersIgnoringModifiers: input.unmodifiedCharacters ?? "",
                    isARepeat: false, keyCode: keyCode) else { return }
            if input.kind == .keyDown {
                if !flags.contains(.command) || !target.performKeyEquivalent(with: event) { responder.keyDown(with: event) }
            } else { responder.keyUp(with: event) }
            return
        }

        guard let x = input.x, let y = input.y else { return }
        let screen = NSPoint(x: window.frame.minX + x * window.frame.width, y: window.frame.maxY - y * window.frame.height)
        let children = (window.childWindows ?? []) + [window.attachedSheet].compactMap { $0 }
        let target = children.reversed().first { $0.isVisible && $0.frame.contains(screen) } ?? window
        guard window.attachedSheet == nil || target !== window else { return }
        let point = target.convertPoint(fromScreen: screen)
        if input.kind == .scroll {
            guard let content = target.contentView, let view = content.hitTest(point),
                  let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(input.deltaY ?? 0), wheel2: Int32(input.deltaX ?? 0), wheel3: 0),
                  let event = NSEvent(cgEvent: wheel) else { return }
            view.scrollWheel(with: event)
            return
        }
        let type: NSEvent.EventType
        switch input.kind {
        case .leftDown: type = .leftMouseDown
        case .leftUp: type = .leftMouseUp
        case .leftDragged: type = .leftMouseDragged
        case .rightDown: type = .rightMouseDown
        case .rightUp: type = .rightMouseUp
        default: return
        }
        if type == .leftMouseDown || type == .rightMouseDown {
            if !target.isKeyWindow { target.makeKeyAndOrderFront(nil) }
            if !NSApp.isActive { NSApp.activate() }
        }
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: time,
                                             windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: input.clickCount ?? 1, pressure: 1) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}
