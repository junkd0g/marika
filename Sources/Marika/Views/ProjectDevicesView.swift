import AppKit
import MarikaCore
import SwiftUI

struct ProjectDevicesView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Bindable var workspace: DeviceWorkspace
    let isVisible: Bool
    @State private var value = ""
    @State private var showsHierarchy = false
    @State private var livePreview = true

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { selector; Spacer(); access; refresh }
                VStack(alignment: .leading) { selector; HStack { access; Spacer(); refresh } }
            }.padding(14)
            Divider()
            if let error = workspace.error { Text(error).foregroundStyle(Theme.attention).textSelection(.enabled).padding(12) }
            if let device = workspace.selected {
                HStack {
                    Label(device.platform.rawValue + (device.physical ? " device" : " simulator") + " · " + device.state, systemImage: "iphone")
                    Spacer()
                    Toggle("Live preview", isOn: $livePreview).toggleStyle(.switch)
                    if !device.physical {
                        if device.isReady {
                            Menu("Power", systemImage: "power") {
                                Button("Shut down simulator", role: .destructive) { Task { await workspace.perform(.shutdown) } }
                            }.menuStyle(.borderlessButton).fixedSize().disabled(workspace.busy)
                        } else {
                            Button("Boot") { Task { await workspace.perform(.boot) } }.disabled(workspace.busy)
                        }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 8)
                GeometryReader { bounds in
                    let wide = bounds.size.width >= 660 && bounds.size.height >= 350
                    let layout = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
                    layout {
                        GeometryReader { geometry in
                            if let frame = workspace.frame, let image = NSImage(data: frame.png) {
                                let size = fitted(image.size, in: geometry.size)
                                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                                    .frame(width: size.width, height: size.height)
                                    .contentShape(Rectangle())
                                    .allowsHitTesting(frame.inputAvailable)
                                    .gesture(DragGesture(minimumDistance: 0).onEnded { gesture in
                                        let x = Int(gesture.startLocation.x / size.width * frame.width)
                                        let y = Int(gesture.startLocation.y / size.height * frame.height)
                                        let endX = Int(gesture.location.x / size.width * frame.width)
                                        let endY = Int(gesture.location.y / size.height * frame.height)
                                        Task { await workspace.perform(abs(x - endX) + abs(y - endY) < 12 ? .tap(x, y) : .swipe(x, y, endX, endY)) }
                                    })
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ContentUnavailableView(device.isReady ? "Waiting for device screen" : "Device is not running", systemImage: "iphone",
                                                       description: Text("Boot an iOS simulator or start an Android emulator, then refresh."))
                            }
                        }.padding(10)
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Button("Inspect") { Task { do { workspace.hierarchy = try await workspace.service.inspect(device); showsHierarchy = true } catch { workspace.error = error.localizedDescription } } }
                                Button("Home") { Task { await workspace.perform(.home) } }
                            }
                            TextField("Text, app identifier or URL", text: $value).textFieldStyle(.workspace)
                            Menu("Send") {
                                Button("Type text") { Task { await workspace.perform(.text(value)) } }
                                Button("Launch app") { Task { await workspace.perform(.launch(value)) } }
                                Button("Open URL") { Task { await workspace.perform(.openURL(value)) } }
                            }.disabled(value.isEmpty)
                            Button("Install app…", action: install)
                            if workspace.frame?.inputAvailable == false {
                                Text("iOS pointer input requires idb and a companion reporting screen dimensions.").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(WorkspaceButtonStyle(compact: true)).workspaceCard(padding: 14)
                            .frame(width: wide ? 244 : nil).disabled(workspace.busy || !device.isReady)
                    }.padding(14)
                }
            } else {
                ContentUnavailableView("Choose a device", systemImage: "iphone.and.arrow.forward",
                    description: Text("iOS requires Xcode simulator tools. Android requires Platform-Tools and a running emulator or an authorized USB device. iOS input and inspection require idb and idb_companion."))
                ForEach(workspace.inventory.notices, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.horizontal) }
                Spacer()
            }
        }.background(Theme.canvas)
            .task { await workspace.refresh() }
            .task(id: "\(isVisible)-\(workspace.selectedID ?? "")-\(livePreview)") {
                guard isVisible else { return }
                repeat {
                    await workspace.capture()
                    if !livePreview { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                } while !Task.isCancelled
            }
            .sheet(isPresented: $showsHierarchy) {
                VStack { ScrollView { Text(workspace.hierarchy).font(Theme.codeSmall).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }; Button("Done") { showsHierarchy = false } }.padding(20).frame(width: 650, height: 480)
            }
            #if DEBUG
            .background(DebugViewMarker(name: "devices-workspace"))
            #endif
    }
    private var selector: some View {
        WorkspaceChoicePicker(title: "Device", selection: Binding(get: { workspace.selectedID ?? "" }, set: { model.selectDevice($0.isEmpty ? nil : $0, project: project) }),
            options: [""] + workspace.inventory.devices.map(\.id)) { id in
                workspace.inventory.devices.first { $0.id == id }.map { $0.name + " · " + $0.platform.rawValue } ?? "Select a device"
            }.frame(maxWidth: 400)
    }
    private var access: some View {
        Toggle("Agent access", isOn: Binding(get: { model.project(id: project.id)?.deviceSettings?.agentAccess == true }, set: { enabled in
            model.updateProject(project.id) { var settings = $0.deviceSettings ?? DeviceSettings(); settings.agentAccess = enabled; $0.deviceSettings = settings }
        })).toggleStyle(.switch).disabled(workspace.selected == nil)
    }
    private var refresh: some View { Button { Task { await workspace.refresh(); await workspace.capture() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(workspace.refreshing) }
    private func fitted(_ size: CGSize, in bounds: CGSize) -> CGSize {
        let scale = min(bounds.width / max(1, size.width), bounds.height / max(1, size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
    private func install() {
        let picker = NSOpenPanel(); picker.message = "Choose a simulator .app bundle or Android APK."; picker.canChooseDirectories = true
        if picker.runModal() == .OK, let url = picker.url { Task { await workspace.perform(.install(url.path)) } }
    }
}
