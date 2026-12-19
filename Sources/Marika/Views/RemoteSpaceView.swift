import AppKit
import ImageIO
import MarikaCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum RemoteSpaceSheet: Identifiable {
    case connect
    case share(UUID)

    var id: String {
        switch self {
        case .connect: "connect"
        case .share(let spaceID): spaceID.uuidString
        }
    }
}

struct RemoteSpaceSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let sheet: RemoteSpaceSheet

    @State private var link = ""
    @State private var working = false
    @State private var error: String?
    @State private var copied = false
    @State private var relay = false
    @State private var address = ""
    @State private var addresses: [String] = []
    @State private var relayConfiguration: PocketRelayConfiguration?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch sheet {
            case .connect: connectForm
            case .share(let id): shareForm(spaceID: id)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.attention).textSelection(.enabled)
            }
            HStack {
                if working || model.remoteSpaces.host.starting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
            }
        }
        .padding(22).frame(width: 465)
        .task {
            if case .share = sheet {
                addresses = PocketServer.localAddresses()
                address = addresses.first ?? ""
                relayConfiguration = PocketWorkspace.savedRelay()
            }
        }
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect a Remote Space").font(.title2.weight(.semibold))
            Text("On the other Mac, open the Space menu and choose Share this Space. Paste its pairing link here.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Pairing link", text: $link)
                .textFieldStyle(.roundedBorder)
                .onSubmit { connect() }
            Button("Connect") { connect() }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                .disabled(working || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private func shareForm(spaceID: UUID) -> some View {
        let host = model.remoteSpaces.host
        if let space = model.workspace.spaces.first(where: { $0.id == spaceID }) {
            Text("Share \(space.name)").font(.title2.weight(.semibold))
            if let active = host.spaceID, active != spaceID {
                Text("Another Space is being shared. Stop that share before starting this one.")
                    .foregroundStyle(.secondary)
                Button("Stop Current Share", role: .destructive) { host.stop() }
            } else if activeShare(host, for: spaceID) {
                if let device = host.deviceName {
                    Label("Paired with \(device)", systemImage: "checkmark.circle").foregroundStyle(Theme.action)
                } else if let pairing = host.pairing {
                    Text("Paste the pairing link into Marika on the other Mac. The link can be used once within five minutes.")
                        .foregroundStyle(.secondary)
                    Button(copied ? "Link Copied" : "Copy Pairing Link") {
                        do {
                            let url = try RemoteSpacePairingLink.link(for: pairing)
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        } catch { self.error = error.localizedDescription }
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                }
                HStack {
                    Button("Show Shared Window") { host.showWindow() }.buttonStyle(WorkspaceButtonStyle(compact: true))
                    Button("Stop Sharing", role: .destructive) { host.stop(); copied = false }
                        .buttonStyle(WorkspaceButtonStyle(kind: .destructive, compact: true))
                }
            } else {
                Text("The other Mac can see and control the Marika window for this Space. Files and agent sessions stay on this Mac.")
                    .foregroundStyle(.secondary)
                if relayConfiguration != nil {
                    Picker("Connection", selection: $relay) {
                        Text("Private local network").tag(false)
                        Text("Configured Pocket relay").tag(true)
                    }
                }
                if !relay, !addresses.isEmpty {
                    Picker("Listen on", selection: $address) {
                        ForEach(addresses, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !relay, addresses.isEmpty {
                    Text("Connect to a private Wi-Fi or Ethernet network to share.").font(.caption).foregroundStyle(.secondary)
                }
                Button("Start Sharing") {
                    error = nil; copied = false
                    Task {
                        do {
                            try await host.start(space: space, from: model, address: address,
                                                 relay: relay ? relayConfiguration : nil)
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                .disabled(host.starting || (!relay && address.isEmpty))
            }
        } else {
            Text("This Space is unavailable.").font(.headline)
        }
    }

    private func activeShare(_ host: RemoteSpaceHost, for space: UUID) -> Bool { host.spaceID == space }

    private func connect() {
        guard !working, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        error = nil; working = true
        let value = link
        Task {
            defer { working = false }
            do {
                let connection = try await model.remoteSpaces.connect(value)
                link = ""
                model.selectedRemoteSpaceID = connection.id
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct RemoteSpaceView: View {
    @Environment(AppModel.self) private var model
    let connection: RemoteSpaceConnection
    @State private var playback = RemoteSpacePlayback()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(connection.name, systemImage: "display.2").font(.headline)
                Text(playback.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Disconnect") { model.selectedRemoteSpaceID = nil }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
            }
            .padding(10).background(Theme.chrome)
            Divider()
            if let image = playback.image {
                RemoteSpaceCanvas(image: image, send: playback.enqueue)
                    .accessibilityLabel("Shared Marika window")
            } else {
                VStack(spacing: 10) {
                    if playback.error == nil { ProgressView().controlSize(.small) }
                    else { Image(systemName: "display.trianglebadge.exclamationmark").font(.title2) }
                    Text(playback.error == nil ? "Connecting to the host Mac…" : "Remote Space unavailable").font(.headline)
                    if let error = playback.error {
                        Text(error).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
        .task(id: connection.id) { await playback.run(connection.connection) }
    }
}

@MainActor
@Observable
private final class RemoteSpacePlayback {
    var image: NSImage?
    var error: String?
    var status: String { image != nil ? "Connected" : error == nil ? "Connecting" : "Offline" }
    @ObservationIgnored private var frameID: UUID?
    @ObservationIgnored private var inputs: [RemoteSpaceInput] = []

    func enqueue(_ input: RemoteSpaceInput) {
        guard frameID != nil, input.isValid else { return }
        if input.kind == .leftDragged, inputs.last?.kind == .leftDragged { inputs.removeLast() }
        if inputs.count >= RemoteSpaceInput.maximumBatchSize {
            if let index = inputs.firstIndex(where: { $0.kind == .leftDragged || $0.kind == .scroll }) { inputs.remove(at: index) }
            else { return }
        }
        inputs.append(input)
    }

    func run(_ connection: PocketConnection) async {
        let transport: RemoteSpaceTransport
        do {
            transport = try RemoteSpaceTransport(endpoint: connection.endpoint, fingerprint: connection.fingerprint, relay: connection.relay)
        } catch { self.error = error.localizedDescription; return }
        image = nil; error = nil; frameID = nil; inputs.removeAll()
        while !Task.isCancelled {
            var request = PocketRequest("remoteSpaceFrame")
            request.token = connection.token
            request.remoteFrameID = frameID
            request.remoteInput = inputs.isEmpty ? nil : inputs
            inputs.removeAll()
            do {
                let response = try await transport.call(request)
                try Task.checkCancellation()
                guard let frame = response.remoteFrame, let next = Self.decode(frame) else {
                    throw AgentError.protocolError("The host sent an unreadable frame.")
                }
                if image?.size != next.size { inputs.removeAll() }
                frameID = frame.id
                image = next
                error = nil
                try await Task.sleep(for: .milliseconds(115))
            } catch {
                image = nil; frameID = nil; inputs.removeAll()
                if Task.isCancelled { break }
                self.error = error.localizedDescription
                try? await Task.sleep(for: .seconds(2))
            }
        }
        image = nil; frameID = nil; inputs.removeAll()
        await transport.close()
    }

    private static func decode(_ frame: RemoteSpaceFrame) -> NSImage? {
        guard (1...1680).contains(frame.width), (1...1680).contains(frame.height),
              frame.jpeg.count <= RemoteSpaceFrame.maximumImageBytes,
              let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == frame.width,
              properties[kCGImagePropertyPixelHeight] as? Int == frame.height,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: frame.width, height: frame.height))
    }
}

private struct RemoteSpaceCanvas: NSViewRepresentable {
    let image: NSImage
    let send: (RemoteSpaceInput) -> Void

    func makeNSView(context: Context) -> CanvasView { CanvasView() }
    func updateNSView(_ view: CanvasView, context: Context) {
        view.image = image
        view.send = send
        view.needsDisplay = true
    }

    final class CanvasView: NSView {
        var image: NSImage?
        var send: ((RemoteSpaceInput) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }

        private var imageRect: NSRect {
            guard let size = image?.size, size.width > 0, size.height > 0 else { return .zero }
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            return NSRect(x: (bounds.width - size.width * scale) / 2, y: (bounds.height - size.height * scale) / 2,
                          width: size.width * scale, height: size.height * scale)
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            dirtyRect.fill()
            image?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            pointer(.leftDown, event)
        }
        override func mouseUp(with event: NSEvent) { pointer(.leftUp, event) }
        override func mouseDragged(with event: NSEvent) { pointer(.leftDragged, event) }
        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            pointer(.rightDown, event)
        }
        override func rightMouseUp(with event: NSEvent) { pointer(.rightUp, event) }
        override func scrollWheel(with event: NSEvent) { pointer(.scroll, event) }
        override func keyDown(with event: NSEvent) { key(.keyDown, event) }
        override func keyUp(with event: NSEvent) { key(.keyUp, event) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.modifierFlags.contains(.command),
                  let character = event.charactersIgnoringModifiers?.lowercased(),
                  ["a", "c", "f", "s", "v", "x", "z"].contains(character) else { return false }
            key(.keyDown, event)
            return true
        }

        private func pointer(_ kind: RemoteSpaceInput.Kind, _ event: NSEvent) {
            let rect = imageRect
            guard rect.width > 0, rect.height > 0 else { return }
            let point = convert(event.locationInWindow, from: nil)
            if [.leftDown, .rightDown, .scroll].contains(kind), !rect.contains(point) { return }
            var input = RemoteSpaceInput(kind)
            input.x = min(1, max(0, (point.x - rect.minX) / rect.width))
            input.y = min(1, max(0, (point.y - rect.minY) / rect.height))
            input.modifiers = modifiers(event)
            if kind == .scroll {
                input.deltaX = min(800, max(-800, event.scrollingDeltaX))
                input.deltaY = min(800, max(-800, event.scrollingDeltaY))
            } else { input.clickCount = min(3, max(1, event.clickCount)) }
            send?(input)
        }

        private func key(_ kind: RemoteSpaceInput.Kind, _ event: NSEvent) {
            var input = RemoteSpaceInput(kind)
            input.modifiers = modifiers(event)
            input.keyCode = event.keyCode
            input.characters = event.characters
            input.unmodifiedCharacters = event.charactersIgnoringModifiers
            send?(input)
        }

        private func modifiers(_ event: NSEvent) -> UInt64 {
            UInt64(event.modifierFlags.intersection([.shift, .control, .option, .command]).rawValue)
        }
    }
}

struct RemoteSpaceRow: View {
    @Environment(AppModel.self) private var model
    let connection: RemoteSpaceConnection
    @State private var error: String?

    var body: some View {
        let selected = model.selectedRemoteSpaceID == connection.id
        Button { model.selectedRemoteSpaceID = connection.id } label: {
            HStack(spacing: 9) {
                Image(systemName: "display.2").frame(width: 16).foregroundStyle(Theme.action)
                Text(connection.name).lineLimit(1)
                Spacer(minLength: 2)
                if selected { Image(systemName: "checkmark").font(.caption) }
                else { Text("Remote").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(connection.name + " remote Space")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .contextMenu {
            Button("Forget Remote Space", role: .destructive) {
                do {
                    try model.remoteSpaces.forget(connection.id)
                    if selected { model.selectedRemoteSpaceID = nil }
                } catch { self.error = error.localizedDescription }
            }
        }
        .alert("Couldn’t forget this Space", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
}
