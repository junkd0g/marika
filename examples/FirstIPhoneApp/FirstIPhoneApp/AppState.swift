import Foundation
import Observation

struct TodoItem: Identifiable, Codable {
    var id = UUID()
    var title: String
    var isComplete = false
}

@MainActor @Observable final class AppState {
    var items: [TodoItem] = []
    var completedCount: Int { items.filter(\.isComplete).count }

    @discardableResult
    func add(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        items.append(TodoItem(title: title))
        return true
    }
}
