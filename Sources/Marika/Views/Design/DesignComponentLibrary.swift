import AppKit
import MarikaCore
import SwiftUI

struct DesignComponentLibrary: View {
    let insert: (DesignComponent) -> Void
    @State private var search = ""

    @State private var group = "All"
    @State private var highlighted: DesignComponent?
    @FocusState private var searching: Bool
    private var current: DesignComponent? {
        if let highlighted, components.contains(highlighted) { return highlighted }
        return components.first
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let current, let index = components.firstIndex(of: current) else { return .ignored }
        highlighted = components[min(max(0, index + step), components.count - 1)]
        return .handled
    }

    private var components: [DesignComponent] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return DesignComponent.allCases.filter {
            (group == "All" || group == $0.group) &&
                (query.isEmpty || ($0.title + " " + $0.summary + " " + $0.group).localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Engineering components").font(.headline)
            TextField("Find a component", text: $search)
                .textFieldStyle(.workspace).foregroundStyle(Theme.ink).focused($searching)
                .accessibilityLabel("Find a component")
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .onSubmit { if let current { insert(current) } }
            Picker("Category", selection: $group) {
                ForEach(["All", "Compute", "Data", "Clients & network"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(components, id: \.self) { component in
                            Button { insert(component) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: component.symbol).font(.system(size: 19))
                                        .foregroundStyle(component.accent.color).frame(width: 32, height: 36)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(component.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
                                        Text(component.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                .background(component == current ? Theme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(component)
                            .onDrag { NSItemProvider(object: (Self.dragPrefix + component.rawValue) as NSString) }
                            .help("Add \(component.title), or drag it onto the canvas")
                            #if DEBUG
                            .background(DebugViewMarker(name: "design-component-" + component.rawValue))
                            #endif
                        }
                        if components.isEmpty { Text("No matching components").foregroundStyle(.secondary).padding(16) }
                    }
                }.onChange(of: current) { _, item in if let item { reader.scrollTo(item) } }
            }
            Divider()
            Text("↑ ↓  Select     ↩  Insert     ·     Drag onto the canvas").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16).frame(width: 398, height: 494).background(Theme.canvas)
        .onAppear { searching = true }
        .onChange(of: group) { highlighted = nil; searching = true }
        .onChange(of: search) { highlighted = nil }
        #if DEBUG
        .background(DebugViewMarker(name: "design-component-library"))
        #endif
    }

    static let dragPrefix = "marika-design-component:"
}
