import MarikaCore
import SwiftUI

struct OpenAPIImportView: View {
    @Environment(\.dismiss) private var dismiss
    let routes: [APIEndpoint]
    let save: ([APIEndpoint]) -> Void
    @State private var selected = Set<String>()
    @State private var target = ""
    private var valid: Bool {
        guard let url = URLComponents(string: target), let host = url.host, !host.isEmpty else { return false }
        return ["http", "https"].contains(url.scheme) && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import OpenAPI routes").font(.title2.bold())
            Text("Choose request templates and verify the server. Add headers, bodies and parameter values in the API Client before sending.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("HTTP server URL", text: $target).textFieldStyle(.workspace)
            HStack {
                Button("Select all") { selected = Set(routes.map(\.id)) }
                Button("Clear") { selected.removeAll() }
                Spacer()
                Text("\(selected.count) of \(routes.count) selected").foregroundStyle(.secondary)
            }
            List(routes) { route in
                Toggle(isOn: Binding(get: { selected.contains(route.id) }, set: { include in
                    if include { selected.insert(route.id) } else { selected.remove(route.id) }
                })) {
                    VStack(alignment: .leading) {
                        Text(route.method + " " + route.path).font(Theme.codeSmall)
                        Text(route.name).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add requests") {
                    save(routes.filter { selected.contains($0.id) }.map {
                        var route = $0
                        route.target = target
                        return route
                    })
                    dismiss()
                }.disabled(!valid || selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 560, height: 470)
            .onAppear { target = routes.first?.target ?? "" }
    }
}
