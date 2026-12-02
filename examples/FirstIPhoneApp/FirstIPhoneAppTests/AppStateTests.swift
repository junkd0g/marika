import Testing
@testable import FirstIPhoneApp

@MainActor struct AppStateTests {
    @Test func rejectsBlankTasksAndTrimsTitles() {
        let state = AppState()
        #expect(!state.add("  "))
        #expect(state.add("  Build an iPhone app  "))
        #expect(state.items.count == 1)
        #expect(state.items[0].title == "Build an iPhone app")
    }

    @Test func completionTracksChanges() {
        let state = AppState()
        state.add("First"); state.add("Second")
        state.items[1].isComplete = true
        #expect(state.completedCount == 1)
        state.items.remove(at: 1)
        #expect(state.completedCount == 0)
    }
}
