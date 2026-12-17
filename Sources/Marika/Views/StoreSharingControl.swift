#if MARIKA_APP_STORE
import SwiftUI

struct StoreSharingControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.allowsStoreSharing },
            set: { enabled in model.setStoreSharing(enabled) }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow sharing with OpenAI")
                Text("When you use AI, Codex can send your prompts, attachments, project code and tool results to OpenAI. This includes code suggestions and scheduled agent tasks. You can turn sharing off in Settings → Agents.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
