import AppKit
import CoreImage.CIFilterBuiltins
import MarikaCore
import SwiftUI

struct PocketSettingsView: View {
    private static let qrContext = CIContext(options: [.useSoftwareRenderer: true])
    @Environment(AppModel.self) private var model
    @State private var relayAddress = ""
    @State private var relayKey = ""
    @State private var relaySetupExpanded = false
    var body: some View {
        Form {
            Section {
                Toggle("Connect Marika Pocket", isOn: Binding(
                    get: { model.workspace.preferences.pocket?.enabled == true },
                    set: { enabled in model.setPocketEnabled(enabled) }
                ))
                Text("Use your iPhone over cellular or any internet connection. Read conversations, send messages and respond to tool approvals while Marika runs on your Mac.").font(.caption).foregroundStyle(.secondary)
                if let error = model.pocket.error { Text(error).font(.caption).foregroundStyle(.red) }
                if model.pocket.starting { ProgressView("Starting secure connection…") }
            }
            if model.workspace.preferences.pocket?.enabled == true {
                Section("Connection") {
                    Picker("Connect through", selection: Binding(get: { model.workspace.preferences.pocket?.connectionMode ?? .internet }, set: { value in
                        model.setPreferences { var settings = $0.pocket ?? PocketSettings(); settings.connectionMode = value; $0.pocket = settings }
                        model.pocket.stop(); Task { await model.pocket.pair(model: model) }
                    })) {
                        Text("Internet relay").tag(PocketConnectionMode.internet)
                        Text("Direct local network").tag(PocketConnectionMode.local)
                    }
                    if model.workspace.preferences.pocket?.connectionMode != .local {
                        Label(model.pocket.relayConnected ? "Relay connected" : "Relay offline or not configured", systemImage: model.pocket.relayConnected ? "checkmark.circle" : "network")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Messages are encrypted between your iPhone and Mac. The relay cannot read them, and your Mac needs no public port.").font(.caption).foregroundStyle(.secondary)
                        DisclosureGroup("Relay setup", isExpanded: $relaySetupExpanded) {
                            TextField("Relay address (wss://…)", text: $relayAddress)
                            SecureField("Relay access key", text: $relayKey)
                            Button("Save relay and pair") { Task {
                                await model.pocket.configureRelay(url: relayAddress, accessKey: relayKey, model: model)
                                relayKey = ""
                                if model.pocket.error == nil { relaySetupExpanded = false }
                            } }
                        }
                    } else {
                        Text("Direct mode requires both devices on the same local network.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Shared projects") {
                    ForEach(model.workspace.projects) { project in
                        Toggle(project.name, isOn: Binding(get: { model.workspace.preferences.pocket?.projectIDs.contains(project.id) == true }, set: { value in
                            model.setPreferences {
                                var settings = $0.pocket ?? PocketSettings()
                                settings.projectIDs.removeAll { $0 == project.id }
                                if value { settings.projectIDs.append(project.id) }
                                $0.pocket = settings
                            }
                        }))
                    }
                }
                Section("Pair your iPhone") {
                    if let pairing = model.pocket.pairing, pairing.expiresAt > Date(), let url = try? pairing.link() {
                        if let image = qrCode(url.absoluteString) {
                            Image(nsImage: image).renderingMode(.original).interpolation(.none).resizable().frame(width: 220, height: 220)
                                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: .infinity)
                        }
                        Text("Scan with your iPhone camera to open Marika Pocket. This code works once and expires after five minutes.").font(.caption).foregroundStyle(.secondary)
                        Button("Copy pairing link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string) }
                    }
                    HStack {
                        Button("New pairing code") { Task { await model.pocket.pair(model: model) } }.disabled(model.pocket.starting)
                        Button("Disconnect phone") { model.pocket.revoke(model: model) }
                    }
                    if let device = model.pocket.deviceName { Label("Paired with \(device)", systemImage: "iphone") }
                    if let endpoint = model.pocket.endpoint { Text(endpoint).font(.caption.monospaced()).foregroundStyle(.secondary) }
                }
            }
        }.formStyle(.grouped).frame(height: 670)
            .onAppear { relayAddress = model.pocket.relayURL; relaySetupExpanded = relayAddress.isEmpty }
    }
    private func qrCode(_ value: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(value.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage, let cg = Self.qrContext.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
