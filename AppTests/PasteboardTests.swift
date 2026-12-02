import AppKit
import Testing
@testable import Lunetta

@MainActor @Test func copyImageFilePutsFileURLAndPNGOnThePasteboard() throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let url = FileManager.default.temporaryDirectory.appending(path: "lunetta-pasteboard-\(UUID().uuidString).png")
    let png = try #require(rep.representation(using: .png, properties: [:]))
    try png.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    try pasteboard.copyImageFile(at: url)

    #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
    #expect(pasteboard.data(forType: .png) == png)
}

@MainActor @Test func copyImageDataPutsFileURLAndPNGOnThePasteboardWithoutReadingDisk() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "lunetta-pasteboard-missing-\(UUID().uuidString).png")
    let png = Data([0x89, 0x50, 0x4e, 0x47])
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    try pasteboard.copyImageData(png, fileURL: url)

    #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
    #expect(pasteboard.data(forType: .png) == png)
}

@MainActor @Test(arguments: [("jpg", "public.jpeg"), ("webp", "org.webmproject.webp")])
func copyImageDataLabelsTheBytesWithTheFilesOwnType(ext: String, type: String) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "lunetta-pasteboard-missing-\(UUID().uuidString).\(ext)")
    let bytes = Data([0xff, 0xd8, 0xff])
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    try pasteboard.copyImageData(bytes, fileURL: url)

    #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
    #expect(pasteboard.data(forType: NSPasteboard.PasteboardType(type)) == bytes)
    #expect(pasteboard.data(forType: .png) == nil)
}

@MainActor @Test func copyTextPutsPlainTextOnThePasteboard() throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    try pasteboard.copyText("one\ntwo")

    #expect(pasteboard.string(forType: .string) == "one\ntwo")
    #expect(pasteboard.data(forType: .png) == nil)
}
