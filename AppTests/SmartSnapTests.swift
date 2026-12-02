import Carbon.HIToolbox
import CoreGraphics
import LunettaCore
import Testing
@testable import Lunetta

private let retina = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2)

/// A dark grab of `retina` with a magenta button at `button`, in pixels from the top left.
private func grab(button: CGRect) throws -> FrozenDisplay {
    let size = DisplayGeometry.pixelSize(of: retina.frame, scale: retina.scale)
    let context = try #require(CGContext(
        data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: button.minX, y: CGFloat(size.height) - button.maxY, width: button.width, height: button.height))
    return FrozenDisplay(display: retina, image: try #require(context.makeImage()))
}

@MainActor @Test func snapperFindsTheButtonInAppKitPointsAndItCropsToTheButtonsPixels() throws {
    let frozen = [try grab(button: CGRect(x: 100, y: 40, width: 60, height: 20))]
    let object = SmartSnapper(frozen: frozen).object(in: retina.frame, sensitivity: ObjectSnap.defaultSensitivity)
    #expect(object == CGRect(x: 50, y: 70, width: 30, height: 10))
    let image = try CaptureCoordinator.crop(object, from: frozen)
    #expect(image.width == 60 && image.height == 20)
}

@MainActor @Test func snapperLooksOnlyInsideTheSelection() throws {
    let snapper = SmartSnapper(frozen: [try grab(button: CGRect(x: 100, y: 40, width: 60, height: 20))])
    let selection = CGRect(x: 40, y: 60, width: 60, height: 30)
    #expect(snapper.object(in: selection, sensitivity: ObjectSnap.defaultSensitivity) == CGRect(x: 50, y: 70, width: 30, height: 10))
}

@MainActor @Test func snapperKeepsTheSelectionWhenNothingStandsOut() throws {
    let snapper = SmartSnapper(frozen: [try grab(button: CGRect(x: 100, y: 40, width: 60, height: 20))])
    let empty = CGRect(x: 0, y: 0, width: 40, height: 40)
    #expect(snapper.object(in: empty, sensitivity: ObjectSnap.sensitivities.upperBound) == empty)
}

@Test(arguments: [
    (kVK_Return, "\r", SnapCommand.capture),
    (kVK_ANSI_KeypadEnter, "\u{3}", .capture),
    (kVK_Space, " ", .capture),
    (kVK_ANSI_Equal, "=", .moreSensitive),
    (kVK_ANSI_Equal, "+", .moreSensitive),
    (kVK_ANSI_KeypadPlus, "+", .moreSensitive),
    (kVK_ANSI_Minus, "-", .lessSensitive),
    (kVK_ANSI_Minus, "_", .lessSensitive),
    (kVK_ANSI_KeypadMinus, "-", .lessSensitive),
] as [(Int, String, SnapCommand)])
func snapKeys(keyCode: Int, characters: String, command: SnapCommand) {
    #expect(SnapCommand(keyCode: keyCode, characters: characters) == command)
}

@Test func otherKeysAreNotSnapCommands() {
    #expect(SnapCommand(keyCode: kVK_ANSI_A, characters: "a") == nil)
    #expect(SnapCommand(keyCode: kVK_Escape, characters: "\u{1B}") == nil)
}

@MainActor @Test func badgeNamesTheKeysOnlyWhileSnapping() {
    #expect(AreaSelectionView.badgeText(width: 120, height: 40, sensitivity: nil) == "120 × 40")
    #expect(AreaSelectionView.badgeText(width: 120, height: 40, sensitivity: 4)
        == "120 × 40  ·  Sensitivity 4/8, − or + to change  ·  Click or Return to capture")
}
