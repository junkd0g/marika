// Place the approved artwork on Marika's white tile and generate the macOS icon.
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

func renderIcon() throws -> Data {
    guard let canvas = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: canvas) else {
        throw IconBuildError(message: "Could not create the icon canvas.")
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 184, yRadius: 184)
    NSColor.white.setFill()
    tile.fill()
    NSColor.black.withAlphaComponent(0.07).setStroke()
    tile.lineWidth = 1
    tile.stroke()

    let artwork = NSImage(size: image.size)
    artwork.addRepresentation(image)
    artwork.draw(in: NSRect(x: 122, y: 122, width: 780, height: 780), from: .zero, operation: .sourceOver, fraction: 1)

    guard let png = canvas.representation(using: .png, properties: [:]) else {
        throw IconBuildError(message: "Could not encode the icon canvas.")
    }
    return png
}

let temporary = files.temporaryDirectory.appendingPathComponent("Marika-\(UUID().uuidString)", isDirectory: true)
let iconset = temporary.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: temporary) }
let rendered = temporary.appendingPathComponent("AppIcon-rendered.png")
try renderIcon().write(to: rendered)

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = String(points * scale)
        let suffix = scale == 2 ? "@2x" : ""
        let destination = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try run("/usr/bin/sips", ["-z", pixels, pixels, rendered.path, "--out", destination.path])
    }
}

let compiled = temporary.appendingPathComponent("AppIcon.icns")
try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", compiled.path])
try Data(contentsOf: compiled).write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
try Data(contentsOf: iconset.appendingPathComponent("icon_512x512.png"))
    .write(to: resources.appendingPathComponent("AppIcon-preview.png"), options: .atomic)
print("Wrote AppIcon.icns and AppIcon-preview.png from AppIcon-source.png.")
