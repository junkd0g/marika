import AppKit
import MarikaCore
import SwiftUI

struct UpdateAvailableBanner: View {
    @Environment(\.openWindow) private var openWindow
    let release: PublishedRelease
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle").foregroundStyle(Theme.action)
            Text("Marika \(release.version.display) is available").fontWeight(.semibold)
            if let build = release.buildNumber { Text("Build \(build)").foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if let url = release.downloadURL {
                Link("Download Update", destination: url)
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
            }
            Button("Update Details") { openWindow(id: "updates") }
                .buttonStyle(WorkspaceButtonStyle(compact: true))
                #if DEBUG
                    .background(DebugViewMarker(name: "update-banner-details"))
                #endif
            Button("Later", action: dismiss)
                .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                #if DEBUG
                    .background(DebugViewMarker(name: "update-banner-later"))
                #endif
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.action.opacity(0.10))
        #if DEBUG
            .background(DebugViewMarker(name: "update-available-banner"))
        #endif
    }
}

struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    @State private var showsInstalledNotes = false
    @State private var copied = false
    private let buildInfo = MarikaBuildInfo()

    private var updates: AppUpdates { model.updates }

    var body: some View {
        let offeredRelease = updates.status == .available && !showsInstalledNotes ? updates.release : nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.app").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
                Text("Marika").font(.system(size: 21, weight: .semibold))
                Spacer()
                Button("Check for Updates") { Task { await updates.check() } }
                    .disabled(updates.status == .checking)
                    #if DEBUG
                        .background(DebugViewMarker(name: "updates-check"))
                    #endif
            }.padding(22)
            HStack(spacing: 12) {
                versionCard("Installed", version: buildInfo.version,
                            detail: [buildInfo.build.map { "Build \($0)" }, buildInfo.channel.capitalized].compactMap { $0 }.joined(separator: " · "))
                if let release = updates.release {
                    versionCard(updates.status == .available ? "Available" : "Latest published",
                                version: release.version.display, detail: [
                                    release.buildNumber.map { "Build \($0)" } ?? "Build number unavailable",
                                    release.isPreview ? "Developer preview" : "Public release",
                                ].joined(separator: " · "))
                } else {
                    versionCard("Available", version: "—", detail: updates.status == .noReleases ? "No compatible release" : "Check for updates")
                }
            }.padding(.horizontal, 22).padding(.bottom, 12)
            HStack {
                Button("Copy Build Info", systemImage: "doc.on.doc") { copied = buildInfo.copy() }
                    .buttonStyle(WorkspaceButtonStyle(compact: true))
                if copied { Text("Copied").font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal, 22).padding(.bottom, 18)
            HStack(alignment: .top, spacing: 10) {
                if updates.status == .checking { ProgressView().controlSize(.small) }
                else { Image(systemName: statusSymbol).foregroundStyle(updates.status == .failed ? Theme.attention : .secondary) }
                VStack(alignment: .leading, spacing: 6) {
                    Text(statusTitle).font(.system(size: 13, weight: .medium))
                    if let error = updates.errorMessage { Text(error).font(.system(size: 12)).foregroundStyle(Theme.attention) }
                    if let checked = updates.lastChecked {
                        Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if updates.status == .available, let release = updates.release {
                    if updates.supportsInstallation {
                        Button("Download and Install…") { updates.install() }
                            .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true)).disabled(!model.canInstallAppUpdate)
                            .help(model.canInstallAppUpdate ? "Review and install the signed update" : "Finish active agents and save editor changes first")
                    } else if let url = release.downloadURL {
                        Link("Download Update", destination: url)
                            .buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                            #if DEBUG
                                .background(DebugViewMarker(name: "updates-download"))
                            #endif
                    } else {
                        Link("View Release", destination: release.url)
                    }
                }
            }.padding(.horizontal, 22).padding(.bottom, 20)
            Divider()
            HStack {
                Text(offeredRelease == nil ? "In this version" : offeredRelease?.downloadURL != nil ? "How to install" : "Release notes")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let offeredRelease, offeredRelease.downloadURL != nil {
                    Link("Release Notes", destination: offeredRelease.url)
                }
                if updates.status == .available {
                    Toggle("Installed version", isOn: $showsInstalledNotes).toggleStyle(.button).controlSize(.small)
                }
            }.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                MarkdownView(text: offeredRelease?.notes ?? marikaReleaseNotes,
                             onOpenLink: { $0.scheme == "https" ? .systemAction : .discarded })
                    .padding(.horizontal, 22).padding(.bottom, 22)
            }
            Divider()
            HStack {
                #if MARIKA_APP_STORE
                Text("Updates are managed by the App Store.").font(.system(size: 11)).foregroundStyle(.secondary)
                #else
                Text("Marika checks for updates on launch.").font(.system(size: 11)).foregroundStyle(.secondary)
                #endif
                Spacer()
                #if !MARIKA_APP_STORE
                Link("All releases", destination: ReleaseChecker.repositoryURL.appendingPathComponent("releases"))
                    .font(.system(size: 11))
                #endif
            }.padding(16)
        }
        .background(Theme.canvas)
        #if DEBUG
            .background(DebugViewMarker(name: "app-updates"))
        #endif
    }

    private func versionCard(_ title: String, version: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(version).font(.title2.weight(.semibold)).textSelection(.enabled)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(title == "Available" && updates.status == .available ? Theme.action.opacity(0.08) : Theme.surface,
                    in: RoundedRectangle(cornerRadius: 9))
    }

    private var statusTitle: String {
        switch updates.status {
        case .idle: "Check for a newer version of Marika."
        case .checking: "Checking for updates…"
        case .current: "You're up to date."
        case .available: "Marika \(updates.release?.version.display ?? "") is available."
        case .noReleases: "No compatible release is available."
        case .failed: "Couldn't check for updates."
        }
    }

    private var statusSymbol: String {
        switch updates.status {
        case .current: "checkmark.circle"
        case .available: "arrow.down.circle"
        case .failed: "exclamationmark.triangle"
        default: "info.circle"
        }
    }
}
