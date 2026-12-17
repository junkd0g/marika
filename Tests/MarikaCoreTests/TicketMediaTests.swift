import Foundation
import Testing
@testable import MarikaCore

struct TicketMediaTests {
    @Test func ticketMediaSurvivesMovingItsOriginalAndReopeningTheWorkspace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ticket-media-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Saved Data")
        let store = Store(root: root)
        let data = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAACAAAAAYCAIAAAAUMWhjAAAAKklEQVR4nGMw6P9PU8QwasGoBaMWjFpAhAX/CwNoikYtGLVg1IJRC4hAAMf9PUzpwlwdAAAAAElFTkSuQmCC"))
        let original = folder.appendingPathComponent("Login screenshot.png")
        try data.write(to: original)
        let imported = try await store.ticketMedia.copy(from: original)
        let pasted = try await store.ticketMedia.saveScreenshot(data)
        #expect(imported.kind == .image)
        #expect(imported.name == original.lastPathComponent)
        #expect(imported.byteCount == Int64(data.count))
        #expect(imported.id != pasted.id)
        try FileManager.default.removeItem(at: original)

        var workspace = Workspace()
        let spaceID = workspace.selectedSpace.id
        let created = workspace.createTicket(in: spaceID)
        let ticket = try #require(created)
        workspace.updateTicket(ticket.id, in: spaceID) { $0.media = [imported, pasted] }
        try await store.save(workspace)

        let reopened = Store(root: root)
        let restored = try #require(try await reopened.loadWorkspace().selectedSpace.tickets.first)
        #expect(restored.media == [imported, pasted])
        #expect(restored.searchableText.contains("Login screenshot.png"))
        #expect(try Data(contentsOf: reopened.ticketMedia.fileURL(for: imported)) == data)
        #expect(try Data(contentsOf: reopened.ticketMedia.fileURL(for: pasted)) == data)
    }

    @Test func videoAndAudioAreCopiedAndUnrelatedFilesAreRejected() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ticket-files-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Store(root: folder.appendingPathComponent("Saved Data"))
        let clip = folder.appendingPathComponent("Screen recording.MOV")
        let sound = folder.appendingPathComponent("Voice note.wav")
        let text = folder.appendingPathComponent("Notes.txt")
        let bytes = Data([1, 2, 3])
        for file in [clip, sound, text] { try bytes.write(to: file) }

        let video = try await store.ticketMedia.copy(from: clip)
        let audio = try await store.ticketMedia.copy(from: sound)
        #expect(video.kind == .video)
        #expect(store.ticketMedia.fileURL(for: video).pathExtension == "mov")
        #expect(audio.kind == .audio)
        #expect(try Data(contentsOf: store.ticketMedia.fileURL(for: audio)) == bytes)
        await #expect(throws: TicketWorkError.self) { try await store.ticketMedia.copy(from: text) }
        await #expect(throws: TicketWorkError.self) { try await store.ticketMedia.copy(from: folder) }
    }
}
