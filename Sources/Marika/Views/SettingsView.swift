import MarikaCore
import SwiftUI

struct SettingsView: View {
    private enum Tab: String { case agents, models, general, editor, updates, pocket }
    @State private var tab: Tab = .agents

    var body: some View {
        TabView(selection: $tab) {
            AgentsSettings()
                .tabItem { Label("Agents", systemImage: "person.2") }
                .tag(Tab.agents)
            ModelSettingsView()
                .tabItem { Label("Models", systemImage: "cpu") }
                .tag(Tab.models)
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            PocketSettingsView()
                .tabItem { Label("Pocket", systemImage: "iphone") }
                .tag(Tab.pocket)
            EditorSettingsView()
                .tabItem { Label("Editor", systemImage: "textformat.size") }
                .tag(Tab.editor)
            UpdatesView().frame(height: 480)
                .tabItem { Label("Updates", systemImage: "arrow.down.app") }
                .tag(Tab.updates)
        }
        .frame(width: 540)
        #if DEBUG
            .onAppear {
                if let value = DebugFixtureSettings.value("MARIKA_SETTINGS_TAB"), let selected = Tab(rawValue: value) { tab = selected }
            }
        #endif
    }
}

private struct AgentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var hasStoredKey = false
    @State private var showsKeySaved = false
    @State private var apiKeyError: String?

    private var billing: Binding<ClaudeBilling> {
        Binding(
            get: { model.workspace.preferences.claudeBilling },
            set: { model.setClaudeBilling($0) })
    }

    var body: some View {
        Form {
            Section {
                #if !MARIKA_APP_STORE
                AgentRow(agent: .claude, installHint: "curl -fsSL https://claude.ai/install.sh | bash", billing: billing.wrappedValue.title) {
                    Picker("Billing", selection: billing) {
                        ForEach(ClaudeBilling.allCases) { Text($0.title).tag($0) }
                    }
                    if model.workspace.preferences.claudeBilling == .apiKey {
                        HStack {
                            SecureField(hasStoredKey ? "Key saved in your Keychain" : "Anthropic API key", text: $apiKey)
                            Button(showsKeySaved ? "Saved" : "Save") {
                                do {
                                    try model.setAnthropicAPIKey(apiKey)
                                    hasStoredKey = true
                                    apiKey = ""
                                    apiKeyError = nil
                                    showsKeySaved = true
                                } catch {
                                    showsKeySaved = false
                                    apiKeyError = error.localizedDescription
                                }
                            }
                            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .onChange(of: apiKey) { _, value in
                            if !value.isEmpty { showsKeySaved = false }
                            apiKeyError = nil
                        }
                        if let apiKeyError {
                            Text(apiKeyError).font(.caption).foregroundStyle(.red)
                        }
                        Text("Charged per token by Anthropic at API rates. Stored only in your Keychain.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                #endif
                #if MARIKA_APP_STORE
                AgentRow(agent: .codex, installHint: nil, billing: "OpenAI account") { Text("Codex is included.") }
                StoreSharingControl()
                #else
                AgentRow(agent: .codex, installHint: "brew install --cask codex", billing: "OpenAI account") {
                    Text("Uses the ChatGPT desktop app or a separate Codex installation.")
                }
                AgentRow(agent: .gemini, installHint: nil, billing: "Google account") {
                    if model.statuses[.gemini]?.readiness != .ready {
                        Link("Install Antigravity CLI ↗", destination: GeminiCLI.installURL)
                    } else { Text("Uses the Antigravity CLI for Gemini models.") }
                }
                #endif
            } header: {
                Text("Agent accounts")
            } footer: {
                Text("Each provider handles sign-in. Manage an account to see its installation and billing details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 430)
        .task {
            if AgentKind.availableProviders.contains(.claude), model.workspace.preferences.claudeBilling == .apiKey {
                hasStoredKey = Keychain.read(account: Keychain.anthropicAPIKey) != nil
            }
        }
    }
}

private struct AgentRow<Details: View>: View {
    @Environment(AppModel.self) private var model
    let agent: AgentKind
    let installHint: String?
    let billing: String
    @ViewBuilder let details: () -> Details
    @State private var expanded = false

    private var status: AgentStatus { model.statuses[agent] ?? AgentStatus() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(agent.displayName).font(.headline)
                Text(billing).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if status.readiness == .ready {
                    AgentSignInButton(agent: agent, title: "Switch account…")
                }
                Button(expanded ? "Done" : "Manage") { expanded.toggle() }.buttonStyle(WorkspaceButtonStyle(compact: true))
            }
            AgentStatusLine(agent: agent, linksToSettings: false)
            if expanded {
                details().font(.callout)
                installation
            }
        }
    }

    @ViewBuilder private var installation: some View {
        if status.readiness == .notInstalled, let installHint {
            HStack {
                Text(installHint)
                    .font(Theme.codeSmall)
                    .textSelection(.enabled)
                Spacer()
                CopyButton(text: installHint)
            }
            .padding(7)
            .surface(cornerRadius: 6)
        } else if let path = status.executable?.path {
            Text([path, status.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · "))
                .font(Theme.codeSmall)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle).textSelection(.enabled)
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Toggle("Task notification banners", isOn: Binding(get: { model.workspace.preferences.taskNotifications ?? true }, set: { enabled in model.setPreferences { $0.taskNotifications = enabled } }))
            Text("Background banners open the related task or approval. Activity remains saved when banners are off.").font(.caption).foregroundStyle(.secondary)
            Picker(
                "New projects use",
                selection: Binding(
                    get: { model.workspace.preferences.defaultAgent },
                    set: { value in model.setPreferences { $0.defaultAgent = value } })
            ) {
                ForEach(AgentKind.availableProviders) { Text($0.displayName).tag($0) }
            }
            Picker(
                "Approvals",
                selection: Binding(
                    get: { model.workspace.preferences.defaultMode.supported(by: model.workspace.preferences.defaultAgent) },
                    set: { value in model.setPreferences { $0.defaultMode = value } })
            ) {
                ForEach(model.workspace.preferences.defaultAgent.approvalModes.filter { $0 != .bypass }) { mode in
                    Text(mode.title(for: model.workspace.preferences.defaultAgent)).tag(mode)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 230)
    }
}
