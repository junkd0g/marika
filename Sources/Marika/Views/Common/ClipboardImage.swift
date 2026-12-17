import AppKit

extension NSPasteboard {
    func pngImage() -> Data? {
        guard let image = NSImage(pasteboard: self), let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}
