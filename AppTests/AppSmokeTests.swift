import AppKit
import Testing
@testable import Lunetta

@Test func hostedInLunettaApp() {
    #expect(Bundle.main.bundleIdentifier == "com.joaopcm.lunetta")
}

@MainActor @Test func menuBarIconIsATemplateImage() throws {
    let image = try #require(NSImage(named: "MenuBarIcon"), "MenuBarIcon is missing from App/Assets.xcassets")
    #expect(image.isTemplate)
    #expect(image.size == NSSize(width: 18, height: 18))
}

@Test func lunettaOpensMP4sOnlyWhenAsked() throws {
    let types = try #require(Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
    let movie = try #require(types.first)
    #expect(types.count == 1)
    #expect(movie["CFBundleTypeName"] as? String == "MPEG-4 movie")
    #expect(movie["LSItemContentTypes"] as? [String] == ["public.mpeg-4"])
    #expect(movie["CFBundleTypeRole"] as? String == "Viewer")
    #expect(movie["LSHandlerRank"] as? String == "Alternate")
}

@MainActor @Test func openWithTakesMPEG4MoviesOnly() {
    for name in ["Recording.mp4", "Clip.m4v", "RECORDING.MP4"] {
        #expect(AppState.opensInTheEditor(URL(filePath: "/tmp/\(name)")), "\(name)")
    }
    for name in ["Clip.mov", "Voice.m4a", "Clip.mpeg4", "capture.png", "README"] {
        #expect(!AppState.opensInTheEditor(URL(filePath: "/tmp/\(name)")), "\(name)")
    }
}
