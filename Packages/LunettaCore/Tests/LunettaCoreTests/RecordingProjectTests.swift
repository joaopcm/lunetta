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
        let data = Data(#"{"schemaVersion": 4}"#.utf8)
        let error = try #require(throws: ProjectError.self) {
            try RecordingProject.decode(data, file: "p.json")
        }
        #expect(error == .unsupportedVersion(found: 4, supported: 3, file: "p.json"))
        let description = try #require(error.errorDescription)
        #expect(description.contains("4") && description.contains("3") && description.contains("p.json"))
    }

    @Test func aVersion1ProjectLoadsAsTheCurrentVersionWithNoTrim() throws {
        var json = try #require(JSONSerialization.jsonObject(with: project().encoded()) as? [String: Any])
        json["schemaVersion"] = 1
        json.removeValue(forKey: "origin")
        json.removeValue(forKey: "trim")
        json.removeValue(forKey: "zooms")
        let decoded = try RecordingProject.decode(JSONSerialization.data(withJSONObject: json), file: "p.json")
        #expect(decoded.schemaVersion == 3)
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
        #expect(project.schemaVersion == 3)
    }

    @Test func zoomsRoundTrip() throws {
        var project = project()
        project.zooms = [ZoomSegment(id: UUID(), start: 1, end: 3, level: 2, spot: CGPoint(x: 0.25, y: 0.75), follow: .locked)]
        #expect(try RecordingProject.decode(project.encoded(), file: "p").zooms == project.zooms)
    }

    @Test func aVersion4ProjectNamesTheNewerLunetta() throws {
        #expect(throws: ProjectError.unsupportedVersion(found: 4, supported: 3, file: "p")) {
            try RecordingProject.decode(fixtureJSON(schemaVersion: 4), file: "p")
        }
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
