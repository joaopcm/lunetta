import Foundation
import Testing
@testable import LunettaCore

struct RecordingProjectTests {
    private func project() -> RecordingProject {
        RecordingProject(
            id: UUID(),
            createdAt: Date(),
            mode: .window,
            region: CGRect(x: 10, y: 20, width: 800, height: 600),
            windowID: 42,
            parts: [
                ProjectPart(screen: "part-1.mov", camera: "part-1-camera.mov", events: "part-1.events", screenStartHostTime: 100.5, cameraStartHostTime: 100.7),
                ProjectPart(screen: "part-2.mov", camera: nil, events: "part-2.events", screenStartHostTime: 200.25, cameraStartHostTime: nil),
            ],
            overlays: ProjectOverlays(clicks: true, keys: false, camera: true, clickColorHex: "#FF3B30", cameraMirrored: true),
            output: ProjectOutput(file: URL(fileURLWithPath: "/tmp/out.mp4"), codec: .hevc, frameRate: .sixty, capsToUHD: true),
            renderedAt: Date()
        )
    }

    private func fixtureJSON(schemaVersion: Int) throws -> Data {
        var json = try #require(JSONSerialization.jsonObject(with: project().encoded()) as? [String: Any])
        json["schemaVersion"] = schemaVersion
        json.removeValue(forKey: "zooms")
        json.removeValue(forKey: "camera")
        json.removeValue(forKey: "cursor")
        return try JSONSerialization.data(withJSONObject: json)
    }

    @Test func aProjectSurvivesARoundTrip() throws {
        let project = project()
        let decoded = try RecordingProject.decode(project.encoded(), file: "p.json")
        #expect(decoded == project)
    }

    @Test func aProjectThatNeverFailedLeavesTheFailureOutSoOlderFilesStillLoad() throws {
        let project = project()
        let json = String(decoding: try project.encoded(), as: UTF8.self)
        #expect(!json.contains("renderFailedAt"))
        #expect(try RecordingProject.decode(Data(json.utf8), file: "p.json").renderFailedAt == nil)

        var failed = project
        failed.renderFailedAt = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(try RecordingProject.decode(failed.encoded(), file: "p.json") == failed)
    }

    @Test func aNewerSchemaSaysWhichVersionsAreInvolved() throws {
        let data = Data(#"{"schemaVersion": 6}"#.utf8)
        let error = try #require(throws: ProjectError.self) {
            try RecordingProject.decode(data, file: "p.json")
        }
        #expect(error == .unsupportedVersion(found: 6, supported: 5, file: "p.json"))
        let description = try #require(error.errorDescription)
        #expect(description.contains("6") && description.contains("5") && description.contains("p.json"))
    }

    @Test func aVersion1ProjectLoadsAsTheCurrentVersionWithNoTrim() throws {
        var json = try #require(JSONSerialization.jsonObject(with: project().encoded()) as? [String: Any])
        json["schemaVersion"] = 1
        json.removeValue(forKey: "origin")
        json.removeValue(forKey: "trim")
        json.removeValue(forKey: "zooms")
        let decoded = try RecordingProject.decode(JSONSerialization.data(withJSONObject: json), file: "p.json")
        #expect(decoded.schemaVersion == 5)
        #expect(decoded.trim == nil)
        #expect(decoded.origin == .recorded)
    }

    @Test func aTrimSurvivesARoundTrip() throws {
        var trimmed = project()
        trimmed.trim = 1.5...42.25
        trimmed.origin = .imported
        #expect(try RecordingProject.decode(trimmed.encoded(), file: "p.json") == trimmed)
    }

    @Test func anEditTimeSurvivesARoundTripAndOlderFilesLoadWithoutOne() throws {
        let project = project()
        #expect(!String(decoding: try project.encoded(), as: UTF8.self).contains("editedAt"))
        #expect(try RecordingProject.decode(project.encoded(), file: "p.json").editedAt == nil)

        var edited = project
        edited.editedAt = Date(timeIntervalSinceReferenceDate: 2000)
        #expect(try RecordingProject.decode(edited.encoded(), file: "p.json") == edited)
    }

    @Test func aVersion2ProjectOpensWithNoZooms() throws {
        let project = try RecordingProject.decode(fixtureJSON(schemaVersion: 2), file: "project.json")
        #expect(project.zooms.isEmpty)
        #expect(project.schemaVersion == 5)
    }

    @Test func zoomsRoundTrip() throws {
        var project = project()
        project.zooms = [ZoomSegment(id: UUID(), start: 1, end: 3, level: 2, spot: CGPoint(x: 0.25, y: 0.75), follow: .locked)]
        #expect(try RecordingProject.decode(project.encoded(), file: "p").zooms == project.zooms)
    }

    @Test func decodedZoomsAreNormalized() throws {
        var json = try #require(JSONSerialization.jsonObject(with: project().encoded()) as? [String: Any])
        let kept = UUID()
        json["zooms"] = [
            ["id": UUID().uuidString, "start": 5, "end": 2, "level": 40, "spot": [3, -2], "follow": "locked"],
            ["id": kept.uuidString, "start": 1, "end": 4, "level": 40, "spot": [3, -2], "follow": "locked"],
        ]
        let decoded = try RecordingProject.decode(JSONSerialization.data(withJSONObject: json), file: "p")
        #expect(decoded.zooms == [ZoomSegment(id: kept, start: 1, end: 4, level: 3, spot: CGPoint(x: 1, y: 0), follow: .locked)])
    }

    @Test func assignedZoomsAreNormalized() {
        var project = project()
        project.zooms = [ZoomSegment(id: UUID(), start: 3, end: 1, level: 2, spot: .zero, follow: .locked)]
        #expect(project.zooms.isEmpty)
    }

    @Test func normalizingZoomsCutsThemToTheRecording() {
        var project = project()
        let id = UUID()
        project.zooms = [
            ZoomSegment(id: id, start: 2, end: 1e300, level: 2, spot: .zero, follow: .locked),
            ZoomSegment(id: UUID(), start: 1e9, end: 2e9, level: 2, spot: .zero, follow: .locked),
        ]
        #expect(project.normalizingZooms(duration: 20).zooms == [ZoomSegment(id: id, start: 2, end: 20, level: 2, spot: .zero, follow: .locked)])
    }

    @Test func aVersion6ProjectNamesTheNewerLunetta() throws {
        #expect(throws: ProjectError.unsupportedVersion(found: 6, supported: 5, file: "p")) {
            try RecordingProject.decode(fixtureJSON(schemaVersion: 6), file: "p")
        }
    }

    @Test func aVersion4ProjectOpensWithNoCursorStyle() throws {
        let project = try RecordingProject.decode(fixtureJSON(schemaVersion: 4), file: "project.json")
        #expect(project.cursor == nil)
        #expect(project.schemaVersion == 5)
    }

    @Test func cursorStyleRoundTrips() throws {
        var project = project()
        project.cursor = CursorStyle(visible: false, size: 2.5, smoothing: 0.4, hidesWhenIdle: true, clickEffect: .shrink)
        #expect(try RecordingProject.decode(project.encoded(), file: "p").cursor == project.cursor)
    }

    @Test func aVersion3ProjectOpensWithNoCameraLayout() throws {
        let project = try RecordingProject.decode(fixtureJSON(schemaVersion: 3), file: "project.json")
        #expect(project.camera == nil)
        #expect(project.schemaVersion == 5)
    }

    @Test func cameraLayoutRoundTrips() throws {
        var project = project()
        project.camera = CameraLayout(placement: CameraPlacement(center: CGPoint(x: 0.25, y: 0.75), height: 0.3), shape: .roundedRectangle, border: false)
        #expect(try RecordingProject.decode(project.encoded(), file: "p").camera == project.camera)
        project.camera = CameraLayout(placement: nil, shape: .roundedSquare, border: true)
        #expect(try RecordingProject.decode(project.encoded(), file: "p").camera == project.camera)
    }

    @Test func aDecodedPlacementIsClampedToTheFrame() throws {
        var json = try #require(JSONSerialization.jsonObject(with: project().encoded()) as? [String: Any])
        json["camera"] = ["placement": ["center": [3, -2], "height": 7], "shape": "circle", "border": true]
        let decoded = try RecordingProject.decode(JSONSerialization.data(withJSONObject: json), file: "p")
        #expect(decoded.camera?.placement == CameraPlacement(center: CGPoint(x: 1, y: 0), height: 1))
    }

    @Test func garbageIsUnreadableAndNamesTheFile() throws {
        let error = try #require(throws: ProjectError.self) {
            try RecordingProject.decode(Data("nope".utf8), file: "p.json")
        }
        guard case .unreadable(let file, _) = error else {
            Issue.record("expected .unreadable, got \(error)")
            return
        }
        #expect(file == "p.json")
    }
}
