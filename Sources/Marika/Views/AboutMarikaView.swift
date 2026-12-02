import AppKit
import MarikaCore
import SwiftUI

struct AboutMarikaView: View {
    @State private var copied = false
    private let bundle = Bundle.main

    private var location: URL {
        if bundle.bundleURL.pathExtension == "app" { return bundle.bundleURL }
        return bundle.executableURL ?? bundle.bundleURL
    }

    private var details: [(label: String, value: String)] {
        let version = value("CFBundleShortVersionString") ?? marikaCoreVersion
        let build = value("CFBundleVersion") ?? "Development"
        let revision = value("MarikaSourceRevision").map { revision in
            String(revision.prefix(12)) + (bundle.object(forInfoDictionaryKey: "MarikaSourceModified") as? Bool == true ? " (working tree modified)" : "")
        }
        return [
            ("Version", "\(version) · Build \(build)"),
            ("Channel", value("MarikaBuildChannel") ?? "Unstamped"),
            ("Built", value("MarikaBuildDate") ?? "Unavailable"),
            ("Source revision", revision ?? "Unavailable"),
            ("App location", location.path),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AppIconMark(size: 48)
                Text("Marika").font(.title2.weight(.semibold))
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                ForEach(details.indices, id: \.self) { index in
                    let row = details[index]
                    GridRow(alignment: .top) {
                        Text(row.label).foregroundStyle(.secondary)
                        Text(row.value).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.font(.callout)
            Divider()
            HStack {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([location]) }
                Spacer()
                if copied { Text("Copied").font(.caption).foregroundStyle(.secondary) }
                Button("Copy Build Info") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copied = pasteboard.setString((["Marika"] + details.map { "\($0.label): \($0.value)" }).joined(separator: "\n"), forType: .string)
                }
            }
        }
        .padding(24).frame(width: 520).background(Theme.canvas)
        #if DEBUG
        .background(DebugViewMarker(name: "about-marika"))
        #endif
    }

    private func value(_ key: String) -> String? { bundle.object(forInfoDictionaryKey: key) as? String }
}
