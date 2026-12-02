import Foundation

public enum IPhoneProjectTemplate {
    public static func files(name: String, bundleID: String) throws -> [String: String] {
        let reserved = Set("Any as associatedtype await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is let nil open operator precedencegroup private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var where while actor async nonisolated Swift SwiftUI Foundation Testing XCTest Observation".split(separator: " ").map(String.init))
        guard name.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,49}$"#, options: .regularExpression) != nil, !reserved.contains(name) else {
            throw AgentError.launchFailed("Use an app name starting with a letter, followed by letters, numbers or underscores (up to 50 characters).")
        }
        guard bundleID.range(of: #"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil, bundleID.count < 200 else {
            throw AgentError.launchFailed("Use a reverse-domain bundle identifier, such as com.example.MyApp.")
        }
        let app = """
        import SwiftUI

        @main
        struct \(name)App: App {
            var body: some Scene { WindowGroup { ContentView() } }
        }
        """
        let model = """
        import Foundation
        import Observation

        struct TodoItem: Identifiable, Codable {
            var id = UUID()
            var title: String
            var isComplete = false
        }

        @MainActor @Observable final class AppState {
            var items: [TodoItem] = []
            var completedCount: Int { items.filter(\\.isComplete).count }

            @discardableResult
            func add(_ title: String) -> Bool {
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return false }
                items.append(TodoItem(title: title))
                return true
            }
        }
        """
        let view = """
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
                        Section("\\(state.completedCount) of \\(state.items.count) completed") {
                            ForEach($state.items) { $item in
                                Toggle(item.title, isOn: $item.isComplete)
                            }
                            .onDelete { state.items.remove(atOffsets: $0) }
                        }
                    }
                    .navigationTitle("\(name)")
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
                .onChange(of: state.items.map { "\\($0.id)-\\($0.title)-\\($0.isComplete)" }) {
                    savedItems = (try? JSONEncoder().encode(state.items)) ?? Data()
                }
            }

            private func addItem() { if state.add(title) { title = "" } }
        }

        #Preview { ContentView() }
        """
        let tests = """
        import Testing
        @testable import \(name)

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
        """
        let uiTests = """
        import XCTest

        final class AppUITests: XCTestCase {
            @MainActor func testAddsTask() {
                let app = XCUIApplication()
                app.launch()
                let field = app.textFields["new-item"]
                XCTAssertTrue(field.waitForExistence(timeout: 10))
                field.tap()
                field.typeText("UI smoke test")
                app.buttons["add-item"].tap()
                XCTAssertTrue(app.switches["UI smoke test"].firstMatch.waitForExistence(timeout: 5))
            }
        }
        """
        var files = ["\(name)/\(name)App.swift": app, "\(name)/AppState.swift": model, "\(name)/ContentView.swift": view,
                     "\(name)Tests/AppStateTests.swift": tests, "\(name)UITests/AppUITests.swift": uiTests,
                     "\(name)/Assets.xcassets/Contents.json": #"{"info":{"author":"xcode","version":1}}"#,
                     "\(name)/Assets.xcassets/AccentColor.colorset/Contents.json": #"{"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{"red":"0.120","green":"0.390","blue":"0.890","alpha":"1.000"}}}],"info":{"author":"xcode","version":1}}"#,
                     ".gitignore": "DerivedData/\n.build/\n*.xcuserstate\nxcuserdata/\n.DS_Store\n",
                     "README.md": "# \(name)\n\nNative Swift 6 / SwiftUI app for iOS 18 and later. Open \(name).xcodeproj in Xcode or use Marika’s iPhone App panel.\n\nSelect the \(name) scheme and an iPhone simulator. Build & Run launches the app; Test runs Swift Testing model tests and the XCTest UI smoke test.\n\nSource folders are automatically synchronized with Xcode. Add Swift files under \(name)/. AppState contains application logic, ContentView contains the UI, and user tasks persist locally using AppStorage.\n\nFor a physical device or App Store release, set a unique bundle ID and your signing team in Xcode, add app icons, and configure distribution there. Simulator builds need no signing account.\n"]
        files["\(name).xcodeproj/project.pbxproj"] = project(name: name, bundleID: bundleID)
        files["\(name).xcodeproj/xcshareddata/xcschemes/\(name).xcscheme"] = scheme(name: name)
        return files
    }

    /// A complete folder is staged and moved once. Existing app folders are never overwritten.
    public static func create(name: String, bundleID: String, at root: URL) throws -> XcodeProject {
        let files = try files(name: name, bundleID: bundleID)
        let root = root.resolvingSymlinksInPath()
        let destination = root.appendingPathComponent(name, isDirectory: true)
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path), !manager.fileExists(atPath: destination.path) else {
            throw AgentError.launchFailed("Choose an existing project folder and an app name whose subfolder does not already exist.")
        }
        let staging = root.appendingPathComponent(".marika-iphone-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for (path, content) in files {
            let target = staging.appendingPathComponent(path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((content + "\n").utf8).write(to: target, options: .atomic)
        }
        try manager.moveItem(at: staging, to: destination)
        return XcodeProject(path: "\(name)/\(name).xcodeproj")
    }

    private static func project(name: String, bundleID: String) -> String {
        let targets = [("10", name, "application", bundleID), ("20", name + "Tests", "bundle.unit-test", bundleID + ".tests"), ("30", name + "UITests", "bundle.ui-testing", bundleID + ".uitests")]
        func id(_ suffix: String) -> String { String(repeating: "0", count: 24 - suffix.count) + suffix }
        var objects = [String]()
        for (key, target, type, bundle) in targets {
            let product = type == "application" ? target + ".app" : target + ".xctest"
            let extra = key == "10" ? "INFOPLIST_KEY_UILaunchScreen_Generation = YES; INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES; INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES; ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;" : (key == "20" ? "TEST_HOST = \"$(BUILT_PRODUCTS_DIR)/\(name).app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/\(name)\"; BUNDLE_LOADER = \"$(TEST_HOST)\";" : "TEST_TARGET_NAME = \(name);")
            objects += [
                "\(id(key)) = {isa = PBXNativeTarget; buildConfigurationList = \(id(key + "1")); buildPhases = (\(id(key + "2")), \(id(key + "3")), \(id(key + "4"))); buildRules = (); dependencies = (\(key == "10" ? "" : id(key + "8") + ",")); fileSystemSynchronizedGroups = (\(id(key + "5"))); name = \(target); productName = \(target); productReference = \(id(key + "6")); productType = \"com.apple.product-type.\(type)\"; };",
                "\(id(key + "5")) = {isa = PBXFileSystemSynchronizedRootGroup; path = \(target); sourceTree = \"<group>\"; };",
                "\(id(key + "6")) = {isa = PBXFileReference; explicitFileType = \(key == "10" ? "wrapper.application" : "wrapper.cfbundle"); path = \(product); sourceTree = BUILT_PRODUCTS_DIR; };",
                "\(id(key + "1")) = {isa = XCConfigurationList; buildConfigurations = (\(id(key + "7")), \(id(key + "9"))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };"
            ]
            for (suffix, kind) in [("2", "PBXSourcesBuildPhase"), ("3", "PBXFrameworksBuildPhase"), ("4", "PBXResourcesBuildPhase")] {
                objects.append("\(id(key + suffix)) = {isa = \(kind); buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };")
            }
            for (suffix, config) in [("7", "Debug"), ("9", "Release")] {
                objects.append("\(id(key + suffix)) = {isa = XCBuildConfiguration; name = \(config); buildSettings = { PRODUCT_NAME = \"$(TARGET_NAME)\"; PRODUCT_BUNDLE_IDENTIFIER = \(bundle); GENERATE_INFOPLIST_FILE = YES; CODE_SIGN_STYLE = Automatic; TARGETED_DEVICE_FAMILY = 1; SUPPORTED_PLATFORMS = \"iphoneos iphonesimulator\"; SWIFT_VERSION = 6.0; \(extra) }; };")
            }
            if key != "10" {
                objects.append("\(id(key + "8")) = {isa = PBXTargetDependency; target = \(id("10")); targetProxy = \(id(key + "80")); };")
                objects.append("\(id(key + "80")) = {isa = PBXContainerItemProxy; containerPortal = \(id("1")); proxyType = 1; remoteGlobalIDString = \(id("10")); remoteInfo = \(name); };")
            }
        }
        objects.append("\(id("1")) = {isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 1600; }; buildConfigurationList = \(id("2")); compatibilityVersion = \"Xcode 16.0\"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = \(id("3")); productRefGroup = \(id("4")); projectDirPath = \"\"; projectRoot = \"\"; targets = (\(id("10")), \(id("20")), \(id("30"))); };")
        objects.append("\(id("3")) = {isa = PBXGroup; children = (\(id("105")), \(id("205")), \(id("305")), \(id("4"))); sourceTree = \"<group>\"; };")
        objects.append("\(id("4")) = {isa = PBXGroup; children = (\(id("106")), \(id("206")), \(id("306"))); name = Products; sourceTree = \"<group>\"; };")
        objects.append("\(id("2")) = {isa = XCConfigurationList; buildConfigurations = (\(id("5")), \(id("6"))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };")
        for (key, config) in [("5", "Debug"), ("6", "Release")] {
            objects.append("\(id(key)) = {isa = XCBuildConfiguration; name = \(config); buildSettings = { CLANG_ENABLE_MODULES = YES; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 18.0; SWIFT_OPTIMIZATION_LEVEL = \"\(config == "Debug" ? "-Onone" : "-O")\"; ENABLE_TESTABILITY = \(config == "Debug" ? "YES" : "NO"); DEBUG_INFORMATION_FORMAT = dwarf; }; };")
        }
        return "// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 77; objects = {\n" + objects.joined(separator: "\n") + "\n}; rootObject = \(id("1")); }"
    }

    private static func scheme(name: String) -> String {
        func reference(_ target: String, id: String, product: String) -> String {
            "<BuildableReference BuildableIdentifier=\"primary\" BlueprintIdentifier=\"\(String(repeating: "0", count: 24 - id.count) + id)\" BuildableName=\"\(product)\" BlueprintName=\"\(target)\" ReferencedContainer=\"container:\(name).xcodeproj\"/>"
        }
        let app = reference(name, id: "10", product: name + ".app")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion="1600" version="1.3">
          <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
            <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">\(app)</BuildActionEntry>
          </BuildActionEntries></BuildAction>
          <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>
            <TestableReference skipped="NO">\(reference(name + "Tests", id: "20", product: name + "Tests.xctest"))</TestableReference>
            <TestableReference skipped="NO">\(reference(name + "UITests", id: "30", product: name + "UITests.xctest"))</TestableReference>
          </Testables></TestAction>
          <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">\(app)</BuildableProductRunnable></LaunchAction>
          <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">\(app)</BuildableProductRunnable></ProfileAction>
          <AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
        </Scheme>
        """
    }
}
