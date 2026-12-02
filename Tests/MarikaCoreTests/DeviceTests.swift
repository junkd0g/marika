import Foundation
import Testing
@testable import MarikaCore

struct DeviceTests {
    private let ios = DeviceTarget(platform: .ios, identifier: "DA889BFA-404C-4D3F-9FA5-A9C06D674C38", name: "iPhone", state: "Booted")
    private let android = DeviceTarget(platform: .android, identifier: "emulator-5554", name: "Pixel", state: "device")

    @Test func inventoriesKeepUnavailableStatesVisibleAndExcludeUnavailableSimulators() throws {
        let simulators = try DeviceCommands.simulators(Data(#"{"devices":{"iOS-18":[{"udid":"one","name":"iPhone","state":"Booted","isAvailable":true},{"udid":"two","name":"Old","isAvailable":false}]}}"#.utf8))
        #expect(simulators.count == 1 && simulators[0].isReady)
        let devices = DeviceCommands.android("List of devices attached\nemulator-5554 device product:sdk model:Pixel_8\nusb123 unauthorized\nusb456 offline\n")
        #expect(devices.count == 3)
        #expect(devices[0].name == "Pixel 8" && !devices[0].physical)
        #expect(devices[1].physical && !devices[1].isReady)
    }

    @Test func actionsUseExactDeviceAndQuoteRemoteShellValues() throws {
        #expect(try DeviceCommands.arguments(.tap(10, 20), target: ios).1 == ["ui", "tap", "10", "20", "--udid", ios.identifier])
        let text = try DeviceCommands.arguments(.text("hello; $(touch nope)"), target: android)
        #expect(text.0 == "adb")
        #expect(text.1 == ["-s", "emulator-5554", "shell", "input", "text", "'hello;%s$(touch%snope)'"])
        #expect(throws: AgentError.self) { try DeviceCommands.arguments(.tap(-1, 20), target: android) }
        #expect(throws: AgentError.self) { try DeviceCommands.arguments(.launch("bad; command"), target: android) }
        #expect(throws: AgentError.self) { try DeviceCommands.arguments(.text("line\nbreak"), target: ios) }
        #expect(throws: AgentError.self) { try DeviceCommands.arguments(.text("--help"), target: ios) }
        var physical = android; physical.physical = true
        #expect(throws: AgentError.self) { try DeviceCommands.arguments(.shutdown, target: physical) }
    }

    @Test func missingPlatformDoesNotHideWorkingDevices() async {
        let service = DeviceService(environment: [:]) { name, args in
            if name == "xcrun" { throw AgentError.launchFailed("Xcode missing") }
            return CommandResult(status: 0, stdout: Data("List of devices attached\nemulator-5554 device model:Pixel\n".utf8), stderr: Data(), timedOut: false)
        }
        let inventory = await service.inventory()
        #expect(inventory.devices.count == 1)
        #expect(inventory.notices.count == 1 && inventory.notices[0].contains("Xcode missing"))
    }

    @Test func screenshotRequiresRealImageAndPreservesCoordinateDimensions() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aqqsAAAAASUVORK5CYII=")!
        let service = DeviceService(environment: [:]) { _, arguments in
            #expect(arguments == ["-s", "emulator-5554", "exec-out", "screencap", "-p"])
            return CommandResult(status: 0, stdout: png, stderr: Data(), timedOut: false)
        }
        let frame = try await service.screenshot(android)
        #expect(frame.width == 1 && frame.height == 1 && frame.inputAvailable)
        let invalid = DeviceService(environment: [:]) { _, _ in CommandResult(status: 0, stdout: Data("not a PNG".utf8), stderr: Data(), timedOut: false) }
        await #expect(throws: AgentError.self) { try await invalid.screenshot(android) }
    }
}
