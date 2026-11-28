import Foundation
import Testing
@testable import Lunetta

private func scratchFile() throws -> URL {
    let file = FileManager.default.temporaryDirectory.appending(path: "LunettaProjectLink-\(UUID().uuidString).mp4")
    try Data("video".utf8).write(to: file)
    return file
}

@Test func theLinkRoundTripsOnAFile() throws {
    let file = try scratchFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let id = UUID()

    try ProjectLink.write(id, to: file)

    #expect(ProjectLink.read(file) == id)
}

@Test func aFileWithoutTheAttributeHasNoLink() throws {
    let file = try scratchFile()
    defer { try? FileManager.default.removeItem(at: file) }

    #expect(ProjectLink.read(file) == nil)
}

@Test func aLinkThatCantBeWrittenSaysWhy() {
    let missing = FileManager.default.temporaryDirectory.appending(path: "LunettaProjectLink-\(UUID().uuidString).mp4")

    #expect(throws: POSIXError(.ENOENT)) {
        try ProjectLink.write(UUID(), to: missing)
    }
}
