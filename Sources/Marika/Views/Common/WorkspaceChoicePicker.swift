import SwiftUI

/// A menu picker with a SwiftUI label that remains legible in inactive light windows.
struct WorkspaceChoicePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options, id: \.self) { value in Text(label(value)).tag(value) }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(label(selection)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.foregroundStyle(Theme.ink).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel(title)
        }
    }
}
