# FirstIPhoneApp

Native Swift 6 / SwiftUI app for iOS 18 and later. Open FirstIPhoneApp.xcodeproj in Xcode or use Marika’s iPhone App panel.

Select the FirstIPhoneApp scheme and an iPhone simulator. Build & Run launches the app; Test runs Swift Testing model tests and the XCTest UI smoke test.

Source folders are automatically synchronized with Xcode. Add Swift files under FirstIPhoneApp/. AppState contains application logic, ContentView contains the UI, and user tasks persist locally using AppStorage.

For a physical device or App Store release, set a unique bundle ID and your signing team in Xcode, add app icons, and configure distribution there. Simulator builds need no signing account.
