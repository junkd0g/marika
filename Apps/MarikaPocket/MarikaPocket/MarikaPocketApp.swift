import SwiftUI

@main
struct MarikaPocketApp: App {
    @State private var state = AppState()
    var body: some Scene { WindowGroup { ContentView().environment(state) } }
}
