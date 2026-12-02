import SwiftUI

let pocketTint = Color(red: 0.22, green: 0.37, blue: 0.96)

struct ContentView: View {
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0
    var body: some View {
        Group {
            if state.connection == nil { ConnectView() }
            else {
                TabView(selection: $tab) {
                    NavigationStack {
                        ProjectListView()
                            .navigationDestination(item: Binding(get: { state.selectedSessionID }, set: { state.selectedSessionID = $0 })) { _ in ConversationView() }
                    }.tabItem { Label("Projects", systemImage: "square.stack.3d.up") }.tag(0)
                    NavigationStack { ActivityView() }.tabItem { Label("Activity", systemImage: "waveform.path") }.tag(1)
                    NavigationStack { ConnectionView() }.tabItem { Label("Connection", systemImage: "desktopcomputer") }.tag(2)
                }
            }
        }.tint(pocketTint)
            .task(id: "\(state.connectionID)-\(state.selectedSessionID?.uuidString ?? "")-\(scenePhase)") {
                guard scenePhase == .active else { return }
                await state.runLiveUpdates()
            }
            .onOpenURL { url in Task { await state.pair(url) } }
    }
}

private struct ConnectView: View {
    @Environment(AppState.self) private var state
    @State private var link = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 16) {
                        Image("BrandMark").resizable().scaledToFit().frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 22))
                        Text("Marika\nPocket").font(.system(size: 48, weight: .bold, design: .rounded)).lineSpacing(-4)
                        Text("Your projects. Your agents.\nRight here on your iPhone.").font(.title3).foregroundStyle(.secondary)
                    }.padding(.top, 32)
                    VStack(alignment: .leading, spacing: 16) {
                        Label("Open Marika on your Mac", systemImage: "desktopcomputer")
                        Label("Settings → Pocket → Connect", systemImage: "link")
                        Label("Scan the QR code with Camera", systemImage: "qrcode.viewfinder")
                    }.font(.callout).padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Or paste a pairing link").font(.headline)
                        TextField("marika-pocket://pair…", text: $link).textContentType(.URL).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                            .padding(14).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12)).accessibilityIdentifier("pairing-link")
                        Button { if let url = URL(string: link) { Task { await state.pair(url) } } } label: {
                            HStack { Spacer(); if state.connecting { ProgressView().tint(.white) }; Text(state.connecting ? "Connecting…" : "Connect to your Mac").bold(); Spacer() }.padding(.vertical, 8)
                        }.buttonStyle(.borderedProminent).disabled(link.isEmpty || state.connecting).accessibilityIdentifier("connect-mac")
                    }
                    if let error = state.error { Text(error).font(.callout).foregroundStyle(.red) }
                    Label("Works over cellular and Wi-Fi. Your agents stay on your Mac.", systemImage: "lock.shield").font(.footnote).foregroundStyle(.secondary)
                }.padding(24)
            }.background(Color(uiColor: .systemGroupedBackground))
        }
    }
}
