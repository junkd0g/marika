import Foundation

/// Applies successful top-level task tool results to Claude's ordered plan.
struct ClaudePlanTracker {
    private var steps: [TodoItem]
    private var pending: [String: (name: String, input: JSONValue)] = [:]

    init(savedPlan: [TodoItem]) { steps = savedPlan }

    mutating func started(id: String, name: String, input: JSONValue) {
        switch name {
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet":
            pending[id] = (name, input)
        default: break
        }
    }

    mutating func finished(id: String, status: ToolStatus, result: JSONValue?, output: String) -> [TodoItem]? {
        guard let call = pending.removeValue(forKey: id), status == .succeeded,
              result?["success"]?.bool != false else { return nil }
        switch call.name {
        case "TodoWrite":
            guard let todos = call.input["todos"]?.array else { return nil }
            steps = todos.compactMap {
                guard let text = $0["content"]?.string else { return nil }
                return TodoItem(text: text, status: Self.status($0["status"]?.string) ?? .pending,
                                activeText: $0["activeForm"]?.string)
            }
        case "TaskCreate":
            let task = result?["task"]
            guard let taskID = task?["id"]?.string ?? Self.createdTaskID(output),
                  let subject = task?["subject"]?.string ?? call.input["subject"]?.string else { return nil }
            steps.removeAll { $0.providerID == nil }
            upsert(TodoItem(text: subject, status: Self.status(task?["status"]?.string) ?? .pending,
                            activeText: task?["activeForm"]?.string ?? call.input["activeForm"]?.string, providerID: taskID))
        case "TaskUpdate":
            guard let taskID = call.input["taskId"]?.string,
                  let index = steps.firstIndex(where: { $0.providerID == taskID }) else { return nil }
            if call.input["status"]?.string == "deleted" {
                steps.remove(at: index)
            } else {
                if let subject = call.input["subject"]?.string { steps[index].text = subject }
                if let activeText = call.input["activeForm"]?.string { steps[index].activeText = activeText }
                if let status = Self.status(call.input["status"]?.string) { steps[index].status = status }
            }
        case "TaskList":
            guard let tasks = result?["tasks"]?.array else { return nil }
            steps = tasks.compactMap { task($0) }
        case "TaskGet":
            guard let value = result?["task"], let step = task(value) else { return nil }
            steps.removeAll { $0.providerID == nil }
            upsert(step)
        default:
            return nil
        }
        return steps
    }

    mutating func clearPendingCalls() { pending.removeAll() }

    private mutating func upsert(_ step: TodoItem) {
        if let index = steps.firstIndex(where: { $0.providerID == step.providerID }) {
            steps[index] = step
        } else {
            steps.append(step)
        }
    }

    private func task(_ value: JSONValue) -> TodoItem? {
        guard let id = value["id"]?.string, let subject = value["subject"]?.string else { return nil }
        let previous = steps.first { $0.providerID == id }
        return TodoItem(text: subject, status: Self.status(value["status"]?.string) ?? previous?.status ?? .pending,
                        activeText: value["activeForm"]?.string ?? previous?.activeText, providerID: id)
    }

    private static func status(_ value: String?) -> TodoItem.Status? {
        switch value {
        case "completed": .completed
        case "in_progress": .inProgress
        case "pending": .pending
        default: nil
        }
    }

    private static func createdTaskID(_ output: String) -> String? {
        output.firstMatch(of: #/^Task #([0-9]+) created successfully:/#).map { String($0.1) }
    }
}
