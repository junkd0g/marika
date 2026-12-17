import MarikaCore
import SwiftUI

struct APINewRequestView: View {
    @Environment(\.dismiss) private var dismiss
    let add: (APIEndpoint) throws -> Void
    @State private var requestProtocol = APIRequestProtocol.http
    @State private var name = ""
    @State private var baseURL = "http://localhost:8080"
    @State private var path = "/"
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New API request").font(.title2.weight(.semibold))
            WorkspaceTabPicker(title: "Request protocol", selection: $requestProtocol,
                               options: APIRequestProtocol.allCases, label: \.rawValue)
                #if DEBUG
                .background(DebugViewMarker(name: "api-new-protocol-picker"))
                #endif
            WorkspaceFormField(title: "Name") {
                TextField("Request name", text: $name).textFieldStyle(.workspace)
                    #if DEBUG
                    .background(DebugViewMarker(name: "api-new-name"))
                    #endif
            }
            WorkspaceFormField(title: requestProtocol == .grpc ? "Server address" : "Base URL") {
                TextField("Server address", text: $baseURL).textFieldStyle(.workspace)
                    #if DEBUG
                    .background(DebugViewMarker(name: "api-new-base"))
                    #endif
            }
            WorkspaceFormField(title: requestProtocol == .grpc ? "RPC method" : "Path") {
                TextField(requestProtocol == .grpc ? "package.Service/Method" : "/path", text: $path)
                    .textFieldStyle(.workspace).accessibilityLabel("Request path or method")
                    #if DEBUG
                    .background(DebugViewMarker(name: "api-new-path"))
                    #endif
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.deletion).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle(kind: .quiet, compact: true))
                Button("Create request") {
                    let request = requestProtocol.makeRequest(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                        path: path.trimmingCharacters(in: .whitespacesAndNewlines))
                    do { try add(request); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).buttonStyle(WorkspaceButtonStyle(kind: .primary, compact: true))
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    #if DEBUG
                    .background(DebugViewMarker(name: "api-create-request"))
                    #endif
            }
        }.padding(22).frame(width: 430).background(Theme.canvas)
            .onChange(of: requestProtocol) { _, choice in
                baseURL = choice == .grpc ? "grpc://localhost:9090" : "http://localhost:8080"
                path = choice == .graphQL ? "/graphql" : choice == .grpc ? "" : "/"
                error = nil
            }
    }
}
