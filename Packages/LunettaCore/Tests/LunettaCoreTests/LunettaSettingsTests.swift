import Foundation
import Observation
import Testing
@testable import LunettaCore

final class MemoryStore: KeyValueStore {
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func set(_ value: String?, forKey key: String) { values[key] = value }
    func bool(forKey key: String) -> Bool? { values[key] as? Bool }
    func set(_ value: Bool, forKey key: String) { values[key] = value }
    func double(forKey key: String) -> Double? { values[key] as? Double }
    func set(_ value: Double, forKey key: String) { values[key] = value }
}

private let desktop = URL(filePath: "/Users/me/Desktop")

@MainActor @Test func defaultsWhenEmpty() {
    let settings = LunettaSettings(store: MemoryStore(), defaultSaveFolder: desktop)
    #expect(settings.saveFolder == desktop)
    #expect(settings.copyToClipboardAfterCapture == false)
}

@MainActor @Test func saveFolderRoundTripsAsPath() {
    let store = MemoryStore()
    let folder = URL(filePath: "/tmp/shots")
    LunettaSettings(store: store, defaultSaveFolder: desktop).saveFolder = folder
    #expect(store.string(forKey: "saveFolderPath") == "/tmp/shots")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).saveFolder.path == folder.path)
}

@MainActor @Test func clipboardRoundTrips() {
    let store = MemoryStore()
    LunettaSettings(store: store, defaultSaveFolder: desktop).copyToClipboardAfterCapture = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).copyToClipboardAfterCapture == true)
}

@MainActor @Test func emptyStoredPathFallsBackToDefault() {
    let store = MemoryStore()
    store.set("", forKey: "saveFolderPath")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).saveFolder == desktop)
}

@MainActor @Test func overlaySettingsDefaultAndRoundTrip() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.overlayCorner == .bottomRight)
    #expect(settings.overlayAutoDismiss == false)
    settings.overlayCorner = .bottomLeft
    settings.overlayAutoDismiss = true
    let reloaded = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(reloaded.overlayCorner == .bottomLeft)
    #expect(reloaded.overlayAutoDismiss == true)
}

@MainActor @Test func unknownCornerFallsBackToDefault() {
    let store = MemoryStore()
    store.set("topMiddle", forKey: "overlayCorner")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).overlayCorner == .bottomRight)
}

@MainActor @Test func thumbnailWidthDefaultsRoundTripsAndClamps() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.thumbnailWidth == 240)
    settings.thumbnailWidth = 300
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).thumbnailWidth == 300)
    settings.thumbnailWidth = 5000
    #expect(settings.thumbnailWidth == 480)
    store.set(10.0, forKey: "thumbnailWidth") // out-of-range value already on disk
    #expect(settings.thumbnailWidth == 190)
    #expect(LunettaSettings.clampWidth(.nan) == 240)
}

@MainActor @Test func windowWallpaperDefaultsOffAndPaddingRoundTripsAndClamps() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.windowCaptureWallpaper == false)
    #expect(settings.windowWallpaperPadding == 64)
    #expect(settings.wallpaperPaddingForWindowCaptures == nil)
    settings.windowCaptureWallpaper = true
    settings.windowWallpaperPadding = 120
    let reloaded = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(reloaded.windowCaptureWallpaper == true)
    #expect(reloaded.wallpaperPaddingForWindowCaptures == 120)
    settings.windowWallpaperPadding = 5000
    #expect(settings.windowWallpaperPadding == 256)
    store.set(-10.0, forKey: "windowWallpaperPadding")
    #expect(settings.windowWallpaperPadding == 0)
    #expect(LunettaSettings.clampPadding(.nan) == 64)
}

private final class ChangeFlag: @unchecked Sendable {
    var raised = false
}

@MainActor private func changeIsSeen<Value: Equatable>(
    _ keyPath: ReferenceWritableKeyPath<LunettaSettings, Value>,
    becomes value: Value
) -> Bool {
    let settings = LunettaSettings(store: MemoryStore(), defaultSaveFolder: desktop)
    let settingsWindow = settings
    let resizeGesture = settings
    let changed = ChangeFlag()
    withObservationTracking { _ = settingsWindow[keyPath: keyPath] } onChange: { changed.raised = true }
    resizeGesture[keyPath: keyPath] = value
    return changed.raised && settingsWindow[keyPath: keyPath] == value
}

@MainActor @Test func changeThroughOneReferenceIsSeenThroughTheOther() {
    #expect(changeIsSeen(\.saveFolder, becomes: URL(filePath: "/tmp/shots")))
    #expect(changeIsSeen(\.copyToClipboardAfterCapture, becomes: true))
    #expect(changeIsSeen(\.playSoundOnCapture, becomes: false))
    #expect(changeIsSeen(\.overlayCorner, becomes: .bottomLeft))
    #expect(changeIsSeen(\.overlayAutoDismiss, becomes: true))
    #expect(changeIsSeen(\.thumbnailWidth, becomes: 300))
    #expect(changeIsSeen(\.freezeScreenWhileSelecting, becomes: true))
    #expect(changeIsSeen(\.showMagnifierWhileSelecting, becomes: true))
    #expect(changeIsSeen(\.windowCaptureWallpaper, becomes: true))
    #expect(changeIsSeen(\.windowWallpaperPadding, becomes: 120))
    #expect(changeIsSeen(\.recordingCodec, becomes: .hevc))
    #expect(changeIsSeen(\.recordingFrameRate, becomes: .thirty))
    #expect(changeIsSeen(\.recordSystemAudio, becomes: true))
    #expect(changeIsSeen(\.recordMicrophone, becomes: true))
    #expect(changeIsSeen(\.recordingCountdown, becomes: false))
    #expect(changeIsSeen(\.recordingSounds, becomes: false))
    #expect(changeIsSeen(\.recordingInput, becomes: AudioInput(id: "usb-1", name: "Desk Mic")))
    #expect(changeIsSeen(\.recordCamera, becomes: true))
    #expect(changeIsSeen(\.cameraBubbleDiameter, becomes: 300))
    #expect(changeIsSeen(\.smartSnapSensitivity, becomes: 6))
    #expect(changeIsSeen(\.recordingCamera, becomes: CameraInput(id: "usb-cam", name: "Desk Cam")))
    #expect(changeIsSeen(\.showPressedKeys, becomes: true))
    #expect(changeIsSeen(\.showMouseClicks, becomes: true))
    #expect(changeIsSeen(\.annotationColor, becomes: "#30D158"))
}

@MainActor @Test func countdownAndSoundsDefaultOnAndAreRemembered() {
    let store = MemoryStore()
    let first = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(first.recordingCountdown && first.recordingSounds)
    first.recordingCountdown = false
    first.recordingSounds = false
    let next = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(!next.recordingCountdown && !next.recordingSounds)
}

@MainActor @Test func theHiddenRenderSettingsDefaultOnAndAreRemembered() {
    let store = MemoryStore()
    let first = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(first.recordsRaw && first.capsRenderToUHD)
    first.recordsRaw = false
    first.capsRenderToUHD = false
    let next = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(!next.recordsRaw && !next.capsRenderToUHD)
}

@MainActor @Test func audioTogglesDefaultOffAndAreRemembered() {
    let store = MemoryStore()
    let first = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(first.recordSystemAudio == false && first.recordMicrophone == false)
    first.recordSystemAudio = true
    first.recordMicrophone = true
    let next = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(next.recordSystemAudio && next.recordMicrophone)
}

@MainActor @Test func recordingCodecDefaultsToH264RoundTripsAndIgnoresUnknownValues() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingCodec == .h264)
    LunettaSettings(store: store, defaultSaveFolder: desktop).recordingCodec = .hevc
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingCodec == .hevc)
    store.set("prores", forKey: "recordingCodec")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingCodec == .h264)
}

@MainActor @Test func recordingFrameRateDefaultsTo60RoundTripsAndIgnoresUnknownValues() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingFrameRate == .sixty)
    LunettaSettings(store: store, defaultSaveFolder: desktop).recordingFrameRate = .thirty
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingFrameRate == .thirty)
    store.set(24, forKey: "recordingFrameRate")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingFrameRate == .sixty)
}

@MainActor @Test func uploadAfterCaptureDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).uploadAfterCapture == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).uploadAfterCapture = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).uploadAfterCapture == true)
}

@MainActor @Test func compressAfterCaptureDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressAfterCapture == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).compressAfterCapture = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressAfterCapture == true)
}

@MainActor @Test func compressCopiedMediaDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressCopiedMedia == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).compressCopiedMedia = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressCopiedMedia == true)
    #expect(changeIsSeen(\.compressCopiedMedia, becomes: true))
}

@MainActor @Test func compressionLevelDefaultsToMediumRoundTripsAndIgnoresUnknownValues() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressionLevel == .medium)
    LunettaSettings(store: store, defaultSaveFolder: desktop).compressionLevel = .high
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressionLevel == .high)
    store.set("extreme", forKey: "compressionLevel")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).compressionLevel == .medium)
    #expect(changeIsSeen(\.compressionLevel, becomes: .low))
}

@MainActor @Test func captureFileFormatDefaultsToPNGRoundTripsAndIgnoresUnknownValues() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).captureFileFormat == .png)
    LunettaSettings(store: store, defaultSaveFolder: desktop).captureFileFormat = .webp
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).captureFileFormat == .webp)
    store.set("gif", forKey: "captureFileFormat")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).captureFileFormat == .png)
    #expect(changeIsSeen(\.captureFileFormat, becomes: .jpeg))
}

@Test(arguments: CaptureFileFormat.allCases) func captureFileFormatIsFoundAgainByItsExtension(format: CaptureFileFormat) {
    #expect(CaptureFileFormat(fileExtension: format.fileExtension) == format)
    #expect(CaptureFileFormat(fileExtension: format.fileExtension.uppercased()) == format)
}

@Test func jpegExtensionIsJPEGAndUnknownExtensionsAreNothing() {
    #expect(CaptureFileFormat(fileExtension: "jpeg") == .jpeg)
    #expect(CaptureFileFormat(fileExtension: "gif") == nil)
    #expect(CaptureFileFormat(fileExtension: "") == nil)
}

@MainActor @Test func pickerPromptExplainedDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).pickerPromptExplained == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).pickerPromptExplained = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).pickerPromptExplained == true)
}

@MainActor @Test func freezeScreenDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).freezeScreenWhileSelecting == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).freezeScreenWhileSelecting = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).freezeScreenWhileSelecting == true)
}

@MainActor @Test func magnifierDefaultsOffAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).showMagnifierWhileSelecting == false)
    LunettaSettings(store: store, defaultSaveFolder: desktop).showMagnifierWhileSelecting = true
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).showMagnifierWhileSelecting == true)
}

@MainActor @Test func captureSoundDefaultsOnAndRoundTrips() {
    let store = MemoryStore()
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).playSoundOnCapture == true)
    LunettaSettings(store: store, defaultSaveFolder: desktop).playSoundOnCapture = false
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).playSoundOnCapture == false)
}

@MainActor @Test func recordingPanelChoicesDefaultOffAndAreRemembered() {
    let store = MemoryStore()
    let first = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(first.recordingChoices == RecordingChoices(systemAudio: false, microphone: false, input: nil, showsKeys: false, showsClicks: false))
    first.recordSystemAudio = true
    first.recordMicrophone = true
    first.recordingInput = AudioInput(id: "usb-1", name: "Desk Mic")
    first.recordCamera = true
    first.recordingCamera = CameraInput(id: "usb-cam", name: "Desk Cam")
    first.showPressedKeys = true
    first.showMouseClicks = true
    let next = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(next.recordingChoices == RecordingChoices(
        systemAudio: true, microphone: true, input: AudioInput(id: "usb-1", name: "Desk Mic"),
        camera: true, cameraInput: CameraInput(id: "usb-cam", name: "Desk Cam"), showsKeys: true, showsClicks: true
    ))
}

@MainActor @Test func choosingTheSystemDefaultInputForgetsTheSavedOne() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    settings.recordingInput = AudioInput(id: "usb-1", name: "Desk Mic")
    settings.recordingInput = nil
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingInput == nil)
    #expect(store.string(forKey: "recordingInputName") == nil)
}

@MainActor @Test func cameraBubbleDiameterDefaultsRoundTripsAndClamps() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.cameraBubbleDiameter == 240)
    settings.cameraBubbleDiameter = 300
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).cameraBubbleDiameter == 300)
    settings.cameraBubbleDiameter = 5000
    #expect(settings.cameraBubbleDiameter == 360)
    settings.cameraBubbleDiameter = 10
    #expect(settings.cameraBubbleDiameter == 96)
    store.set(Double.nan, forKey: "cameraBubbleDiameter")
    #expect(settings.cameraBubbleDiameter == 240)
}

@MainActor @Test func smartSnapSensitivityDefaultsRoundTripsAndClamps() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.smartSnapSensitivity == 4)
    settings.smartSnapSensitivity = 6
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).smartSnapSensitivity == 6)
    settings.smartSnapSensitivity = 50
    #expect(settings.smartSnapSensitivity == 8)
    settings.smartSnapSensitivity = -3
    #expect(settings.smartSnapSensitivity == 1)
    store.set(Double.nan, forKey: "smartSnapSensitivity")
    #expect(settings.smartSnapSensitivity == 4)
}

@MainActor @Test func choosingTheSystemCameraForgetsTheSavedOne() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.recordCamera == false && settings.recordingCamera == nil)
    settings.recordingCamera = CameraInput(id: "usb-cam", name: "Desk Cam")
    settings.recordingCamera = nil
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingCamera == nil)
    #expect(store.string(forKey: "recordingCameraName") == nil)
}

@MainActor @Test func anInputSavedWithoutANameIsNamedByItsID() {
    let store = MemoryStore()
    store.set("usb-1", forKey: "recordingInputID")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).recordingInput == AudioInput(id: "usb-1", name: "usb-1"))
}

@MainActor @Test func annotationColorDefaultsRoundTripsAndRejectsInvalidHex() {
    let store = MemoryStore()
    let settings = LunettaSettings(store: store, defaultSaveFolder: desktop)
    #expect(settings.annotationColor == "#FF3B30")
    settings.annotationColor = "#30d158"
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).annotationColor == "#30D158")
    store.set("invalid", forKey: "annotationColor")
    #expect(LunettaSettings(store: store, defaultSaveFolder: desktop).annotationColor == "#FF3B30")
}

@Test func aVideosFrameRateRoundsToTheNearestRecordingFrameRate() {
    #expect(RecordingFrameRate.nearest(to: 29.97) == .thirty)
    #expect(RecordingFrameRate.nearest(to: 24) == .thirty)
    #expect(RecordingFrameRate.nearest(to: 59.94) == .sixty)
    #expect(RecordingFrameRate.nearest(to: 120) == .sixty)
    #expect(RecordingFrameRate.nearest(to: 0) == nil)
}
