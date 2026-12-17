# Native iPhone apps

Open **iPhone App** from a project's **+** menu. This panel works with local folders on macOS.
It uses Apple's `xcodebuild` and `simctl`; projects remain ordinary editable Xcode projects.

## First app

1. Open the folder where you want to work in Marika.
2. Choose **iPhone App → Create SwiftUI app**. Enter an app name such as `Pocket` and a unique
   reverse-domain bundle identifier such as `com.example.Pocket`.
3. Select the Xcode project, scheme and an installed iPhone simulator.
4. Choose **Build & Run**. Marika builds, boots the simulator if needed, installs the app,
   launches it, and opens its screen in **Devices**.
5. Edit the Swift files in Code or open the project in Xcode. Run **Test** to execute the
   scheme's model and UI tests. Build errors link to their source lines; full output and
   Xcode test result bundles are available in the panel.

This repository also includes a runnable [FirstIPhoneApp example](../examples/FirstIPhoneApp/README.md).
Open its folder to try the workflow immediately. It was generated using this same starter.

Creation adds a new app subfolder and refuses to overwrite an existing one. The starter uses
Swift 6, SwiftUI, Observation and an iOS 18 deployment target. It contains a small task list,
local persistence, an asset catalog, a shared Xcode scheme, Swift Testing model tests and an
XCTest UI smoke test. Source folders are synchronized with Xcode, so new Swift files are
included automatically. The starter is an editable foundation, not a finished product design.

Existing `.xcodeproj` and `.xcworkspace` packages are discovered up to five folder levels deep;
dependency/build folders and symlinks are skipped. A scheme must build one iOS app target.
Build products are stored in Marika's user cache, separately for each workspace. Project,
scheme and simulator choices are saved with the project. Builds run the project's own build
scripts and resolve its dependencies, just as Xcode does. Cancel stops the running command
and its subprocesses. Output is bounded to keep large build logs from consuming all memory.

## Xcode and device setup

Install full Xcode and an iOS simulator runtime from Xcode settings. Marika respects an explicit
`DEVELOPER_DIR` and a full Xcode selected by `xcode-select`. If only Command Line Tools are
selected, it can use `/Applications/Xcode.app` (or `Xcode-beta.app`) for these operations without
changing the system-wide selection. Xcode license/first-launch setup must be completed in Xcode.

Simulator builds disable code signing and do not need a developer account. Building for a
physical iPhone, signing, archives, TestFlight and App Store submission remain in Xcode for now.
The generated starter also needs a product-specific design and app icon before distribution.

Screenshots, app installation and launch work through Xcode. Pointer input, typing and
accessibility inspection in Devices additionally need `idb` and `idb_companion`, as described in
[engineering tools](engineering-tools.md).

## Agent tools

- `ios_project_info` returns Xcode projects, the selected project's schemes and available
  iPhone simulators. It does not build or launch an app.
- `ios_create_app` creates a starter in the calling chat's working directory, including its
  isolated Git worktree when present.
- `ios_build` builds, tests or runs a selected project/scheme and returns output and artifact
  paths. Build/test/run are unavailable in read-only mode.

Agents must have access to the selected simulator in **Devices** to test or run an app.
The grant is checked again before simulator actions. Creating or building source does not grant
device access. Build files stay within the caller's workspace; agents do not silently build
the main checkout when working in a worktree. These tools are local to macOS and do not run
through SSH runtimes.

## Verification

`swift test --no-parallel --filter IPhoneDevelopmentTests` checks generation safety, project
discovery, compiler diagnostics, build products, device authorization and persistence with
local fixtures. `python3 scripts/ui-iphone-development.py` checks the native panel and restart.

An explicit live Xcode smoke check is also available:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
MARIKA_IPHONE_SMOKE_ROOT=/tmp/a-new-iphone-fixture \
MARIKA_IPHONE_SMOKE_SIMULATOR=<installed-simulator-uuid> \
swift test --no-parallel --filter IPhoneDevelopmentTests.liveXcodeStarter
```

This creates `FirstIPhoneApp` in a new folder, builds it, installs and launches it on the named
simulator, runs its model/UI tests, and saves logs and a screenshot. Choose a test simulator;
this check actually operates it. Omit the environment variables for fixture-only tests.

Apple references: [Xcode command-line tools](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference),
[creating an Xcode project](https://developer.apple.com/documentation/xcode/creating-an-xcode-project-for-an-app).
