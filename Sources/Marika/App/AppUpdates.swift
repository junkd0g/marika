import AppKit
import MarikaCore
import Observation
#if !MARIKA_APP_STORE
import Sparkle
#endif

@MainActor
@Observable
final class AppUpdates: NSObject {
    enum Status: String { case idle, checking, current, available, noReleases, failed }
    let installedVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? marikaCoreVersion
    let installedBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Development"
    private(set) var status = Status.idle
    private(set) var release: PublishedRelease?
    private(set) var lastChecked: Date?
    private(set) var errorMessage: String?
    private var dismissedRelease: PublishedRelease?
    @ObservationIgnored private var checkedAtLaunch = false
    @ObservationIgnored private let checker = ReleaseChecker()
    #if !MARIKA_APP_STORE
    @ObservationIgnored private var sparkle: SPUStandardUpdaterController?
    @ObservationIgnored private var postponedInstallation: Task<Void, Never>?
    #endif
    @ObservationIgnored var allowRelaunch: () -> Bool = { false }
    #if DEBUG
        @ObservationIgnored var releaseOverride: (@Sendable () async throws -> PublishedRelease?)?
    #endif

    var supportsInstallation: Bool {
        #if MARIKA_APP_STORE
        false
        #else
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true
            && Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true
            && SignedUpdateConfiguration(
            feedURL: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            publicKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) != nil
        #endif
    }

    var announcement: PublishedRelease? {
        guard status == .available, let release, dismissedRelease != release else { return nil }
        return release
    }

    func dismissAnnouncement() { dismissedRelease = release }

    func checkAtLaunch() async {
        #if !MARIKA_APP_STORE
        #if DEBUG
        if DebugFixtureSettings.value("MARIKA_LIVE_UPDATES") != "1",
           DebugFixtureSettings.value("MARIKA_DEMO") == "1" || DebugFixtureSettings.value("MARIKA_DRIVER") != nil { return }
        #endif
        guard !checkedAtLaunch, Bundle.main.bundleURL.pathExtension == "app" else { return }
        checkedAtLaunch = true
        if supportsInstallation {
            let updater = startSparkle().updater
            if updater.automaticallyChecksForUpdates, updater.canCheckForUpdates {
                updater.checkForUpdatesInBackground()
            }
            return
        }
        await check()
        #endif
    }

    func check() async {
        #if MARIKA_APP_STORE
        NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
        #else
        if supportsInstallation {
            startSparkle().checkForUpdates(nil)
            return
        }
        guard status != .checking else { return }
        status = .checking; errorMessage = nil
        do {
            let latest: PublishedRelease?
            #if DEBUG
                if let releaseOverride { latest = try await releaseOverride() }
                else { latest = try await publishedUpdate() }
            #else
                latest = try await publishedUpdate()
            #endif
            try Task.checkCancellation()
            release = latest; lastChecked = Date()
            guard let latest else { status = .noReleases; return }
            guard let installed = ReleaseVersion(installedVersion) else {
                status = .failed; errorMessage = "This build has an unrecognized version. You can view releases on GitHub."; return
            }
            status = latest.isNewer(than: installed, build: installedBuild) ? .available : .current
        } catch is CancellationError {
            status = .idle
            checkedAtLaunch = false
        } catch {
            status = .failed; errorMessage = error.localizedDescription
        }
        #endif
    }

    private func publishedUpdate() async throws -> PublishedRelease? {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard let version = ReleaseVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") else { return nil }
        return try await checker.websiteRelease(architecture: architecture, macOSVersion: version)
    }

    #if !MARIKA_APP_STORE
    private func startSparkle() -> SPUStandardUpdaterController {
        if let sparkle { return sparkle }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        sparkle = controller
        controller.startUpdater()
        return controller
    }
    #endif
}

#if !MARIKA_APP_STORE
extension AppUpdates: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock install: @escaping () -> Void) -> Bool {
        guard !allowRelaunch() else { return false }
        errorMessage = "Waiting for agents to finish and editor changes to be saved before restarting."
        postponedInstallation?.cancel()
        postponedInstallation = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                guard allowRelaunch() else { continue }
                postponedInstallation = nil
                errorMessage = nil
                install()
                return
            }
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        postponedInstallation?.cancel()
        postponedInstallation = nil
        errorMessage = nil
    }
}
#endif

extension AppModel {
    func configureUpdater() {
        updates.allowRelaunch = { [weak self] in self?.canInstallAppUpdate == true }
    }

    var canInstallAppUpdate: Bool {
        isReady && !workspaceLoadFailed && !controllers.values.contains(where: \.isBusy)
            && !allEditors.contains(where: { $0.documents.contains(where: { $0.isModified || $0.isSaving }) }) && storageError == nil
    }
}
