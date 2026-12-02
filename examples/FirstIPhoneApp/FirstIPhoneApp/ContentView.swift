import SwiftUI

struct ContentView: View {
    @State private var state = AppState()
    @State private var title = ""
    @AppStorage("savedItems") private var savedItems = Data()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("What would you like to do?", text: $title)
                            .accessibilityIdentifier("new-item")
                            .onSubmit(addItem)
                        Button("Add", systemImage: "plus", action: addItem)
                            .labelStyle(.iconOnly)
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("add-item")
                    }
                }
                Section("\(state.completedCount) of \(state.items.count) completed") {
                    ForEach($state.items) { $item in
                        Toggle(item.title, isOn: $item.isComplete)
                    }
                    .onDelete { state.items.remove(atOffsets: $0) }
                }
            }
            .navigationTitle("FirstIPhoneApp")
            .toolbar { EditButton() }
            .overlay {
                if state.items.isEmpty {
                    ContentUnavailableView("Your first native app", systemImage: "checklist",
                        description: Text("Add a task above to get started."))
                        .allowsHitTesting(false).padding(.top, 100)
                }
            }
        }
        .onAppear { state.items = (try? JSONDecoder().decode([TodoItem].self, from: savedItems)) ?? [] }
        .onChange(of: state.items.map { "\($0.id)-\($0.title)-\($0.isComplete)" }) {
            savedItems = (try? JSONEncoder().encode(state.items)) ?? Data()
        }
    }

    private func addItem() { if state.add(title) { title = "" } }
}

#Preview { ContentView() }
