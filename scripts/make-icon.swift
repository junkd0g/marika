// Generate the macOS icon and development preview from the finished artwork.
// Run from the repository root: swift scripts/make-icon.swift
import AppKit

struct IconBuildError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

let files = FileManager.default
let resources = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("Resources", isDirectory: true)
let source = resources.appendingPathComponent("AppIcon-source.png")
guard let image = NSBitmapImageRep(data: try Data(contentsOf: source)),
      image.pixelsWide == image.pixelsHigh, image.pixelsWide >= 1024, image.hasAlpha else {
    throw IconBuildError(message: "Use a square PNG with transparency and at least 1024 pixels per side.")
}

func run(_ executable: String, _ arguments: [String]) throws {
    let task = Process()
    let executableURL = URL(fileURLWithPath: executable)
    task.executableURL = executableURL
    task.arguments = arguments
    task.standardOutput = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        throw IconBuildError(message: "\(executableURL.lastPathComponent) exited with status \(task.terminationStatus).")
    }
}

let temporary = files.temporaryDirectory.appendingPathComponent("Marika-\(UUID().uuidString)", isDirectory: true)
let iconset = temporary.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: temporary) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = String(points * scale)
        let suffix = scale == 2 ? "@2x" : ""
        let destination = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try run("/usr/bin/sips", ["-z", pixels, pixels, source.path, "--out", destination.path])
    }
}

let compiled = temporary.appendingPathComponent("AppIcon.icns")
try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", compiled.path])
try Data(contentsOf: compiled).write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
try Data(contentsOf: iconset.appendingPathComponent("icon_512x512.png"))
    .write(to: resources.appendingPathComponent("AppIcon-preview.png"), options: .atomic)
print("Wrote AppIcon.icns and AppIcon-preview.png from AppIcon-source.png.")
