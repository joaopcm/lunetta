# Native video editor, slice 2: editor shell, trim and save (implementation plan)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Any recording opens in a native editor from its card, its Upload History row or Finder's Open With. You can play, scrub and trim it, and Save renders into the same file and uploads it again behind the same link.

**Architecture:**
- The project gains a trim (schema version 2).
- Timeline math moves to LunettaCore as segments, so trim and slice 3's cuts share one mapping.
- `ProjectComposition` builds only the kept segments, and can build a preview at window size.
- The editor window lives in LunettaStudio: an `AVPlayerView` showing the same composition, a transport, and a custom timeline with trim handles. Slice 3 adds clips to that same timeline.
- Save writes the project and goes through the existing `RenderQueue` and card. A rendered MP4 carries its project's ID in an extended attribute.
- An MP4 with no project gets imported into a new one, so every video edits through the same pipeline.

**Tech Stack:** Swift 6, AppKit, AVFoundation/AVKit (`AVPlayer`, `AVPlayerView`, `AVVideoComposition`), Core Image on Metal, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-28-native-video-editor-design.md`. Before starting, read decisions 8, 10 and 12 to 15, the editor sketch and the Slices table. Read the slice 1 plan for the names this builds on.

## Global Constraints

- macOS deployment target 15.0. Packages keep `swift-tools-version: 6.0` and `platforms: [.macOS(.v15)]`.
- No new third-party dependencies.
- LunettaCore keeps building and testing on Linux, with no AppKit, AVFoundation, CoreImage or CoreMedia imports there. Timeline and trim math go in LunettaCore (decision 15).
- One renderer drives preview and export (decision 8). The preview uses `ProjectComposition`, never a separate drawing path.
- Saving renders into the same file. If it was uploaded, it goes up again behind the same key (decision 12).
- There are three ways into the editor: the card, an Upload History row, and Open With Lunetta in Finder. The MP4's extended attribute `com.joaopcm.lunetta.project` holds the project's UUID (decision 13).
- An MP4 with no project still opens (decision 14).
- Closing a card never cancels its render. A failed render names its reason and offers Try Again (slice 1).
- Every budget failure names the budget, the limit and the ask.
- Zero code comments, except a "why" the code can't carry.
- Commits use the repo's conventional style (`feat(editor): ...`). No co-author lines.

## Review Focus

1. **Moved or renamed file.** You rename the rendered MP4 in Finder, then use Open With: the project's `output.file` follows the new path, and Save renders there, not at the old path. Test in Task 4: `aMovedFileUpdatesItsProjectsOutput`.
2. **Save twice in a row.** You save, reopen and save again while the first render is still queued. Both render in order, and the file ends up with the second trim. Test in Task 7: `aSecondSaveRendersAfterTheFirstAndWins`.
3. **Uploaded to a bucket Settings no longer points at.** Save uploads a new object instead of failing. The history record and the clipboard get the new link, and the toast says the link changed. Test in Task 7: `reuploadingToAnotherBucketReportsTheNewLink`.
4. **Project gone.** The project expired, the MP4 came from elsewhere, or it predates slice 1. The editor opens on an imported copy and never writes over the original until Save. Test in Task 4: `anMP4WithoutAProjectIsImportedNotEditedInPlace`.
5. **Raw media missing from an existing project.** For example, someone deleted `screen-0.mp4` by hand. The editor doesn't open, and the error names the missing file. Test in Task 6: `aProjectMissingItsMediaRefusesToOpenAndNamesTheFile`.

---

### Task 1: Project schema version 2 with a trim

**Files:**
- Modify: `Packages/LunettaCore/Sources/LunettaCore/Studio/RecordingProject.swift`
- Test: `Packages/LunettaCore/Tests/LunettaCoreTests/RecordingProjectTests.swift`

**Interfaces:**
- Produces:
  - `RecordingProject.currentSchemaVersion = 2`
  - `public var trim: ClosedRange<Double>?`: seconds on the output timeline before any trim, nil for the whole recording; init param defaulting to nil
  - `public var origin: ProjectOrigin`: `public enum ProjectOrigin: String, Codable, Sendable { case recorded, imported }`; defaults to `.recorded` when the key is missing
  - `RecordingProject.decode(_:file:)` accepts versions 1 and 2 and returns `schemaVersion == 2`

- [ ] **Step 1: Write the failing tests.**
  - `aVersion1ProjectLoadsAsVersion2WithNoTrim`: decode a version 1 JSON fixture (copy the shape `encoded()` produces today, `"schemaVersion": 1`). Expect `schemaVersion == 2`, `trim == nil` and `origin == .recorded`.
  - `aTrimSurvivesARoundTrip`: `trim: 1.5...42.25` encodes and decodes back equal.
  - `aVersion3ProjectNamesTheVersionItCantRead`: decoding throws `.unsupportedVersion(found: 3, supported: 2, file:)`.
- [ ] **Step 2: Run** `(cd Packages/LunettaCore && swift test --filter RecordingProjectTests)`. Expected: FAIL. `trim` doesn't exist, and version 1 is rejected.
- [ ] **Step 3: Implement.**
  - Accept `1...currentSchemaVersion` in the probe and set `schemaVersion = currentSchemaVersion` after decoding.
  - Decode `origin` with `decodeIfPresent ?? .recorded`. That needs a custom `init(from:)`; keep the synthesized `encode(to:)`.
  - A version 1 Lunetta reading a version 2 file must refuse it rather than render untrimmed, and the version bump gives that for free.
- [ ] **Step 4: Run** the LunettaCore tests. Expected: PASS, including every existing project test.
- [ ] **Step 5: Commit** `feat(editor): store a trim in recording projects (schema version 2)`.

### Task 2: Timeline segments in LunettaCore

`ProjectTimeline` moves out of LunettaStudio and maps output time through the kept segments, so trim (now) and cuts (slice 3) share one mapping.

**Files:**
- Move: `Packages/LunettaStudio/Sources/LunettaStudio/ProjectTimeline.swift` to `Packages/LunettaCore/Sources/LunettaCore/Studio/ProjectTimeline.swift`
- Move: `Packages/LunettaStudio/Tests/LunettaStudioTests/ProjectTimelineTests.swift` to `Packages/LunettaCore/Tests/LunettaCoreTests/ProjectTimelineTests.swift`
- Modify: `Packages/LunettaStudio/Sources/LunettaStudio/StudioCompositor.swift` (only for the import, if needed)

**Interfaces:**
- Produces:
  - `public struct TimelineSegment: Equatable, Sendable { public let part: Int; public let partStart: Double; public let duration: Double }`: `partStart` is seconds into that part's screen file
  - `public init(project: RecordingProject, partDurations: [Double])`: the precondition stays. Segments are every part whole, minus whatever `project.trim` leaves out.
  - `public let segments: [TimelineSegment]`, `public let duration: Double` (the sum of the segment durations), and `public let untrimmedDuration: Double`
  - `public func locate(_ t: Double) -> (part: Int, partTime: Double, hostTime: Double)`, where `t` is output time after the trim

- [ ] **Step 1: Write the failing tests.**
  - `aTrimInsideOnePartKeepsOneSegment`: two parts of 10 s and 5 s, trim `2...8`. Expect `segments == [.init(part: 0, partStart: 2, duration: 6)]`, `duration == 6`, and `locate(0).partTime == 2`.
  - `aTrimAcrossAPauseKeepsTheTailOfOneAndTheHeadOfTheNext`: same parts, trim `8...12`. Expect segments `(0, 8, 2)` and `(1, 0, 2)`, and `locate(3)` gives part 1 at `partTime` 1.
  - `noTrimKeepsEveryPartWhole`.
  - `aTrimPastTheEndIsClampedToTheRecording`: trim `12...99`, so `duration == 3`.
  - Keep the existing tests.
- [ ] **Step 2: Run** `(cd Packages/LunettaCore && swift test --filter ProjectTimelineTests)` on Linux. Expected: FAIL, since there's no `segments` and the type isn't in LunettaCore yet.
- [ ] **Step 3: Move the type and implement the segments.** Clamp the trim to `0...untrimmedDuration`. Drop zero-length segments.
- [ ] **Step 4: Run** the LunettaCore and LunettaStudio tests. Expected: PASS.
- [ ] **Step 5: Commit** `refactor(editor): map output time through timeline segments in LunettaCore`.

### Task 3: The composition honors the trim and builds a preview size

**Files:**
- Modify: `Packages/LunettaStudio/Sources/LunettaStudio/ProjectComposition.swift`
- Test: `Packages/LunettaStudio/Tests/LunettaStudioTests/ProjectExporterTests.swift` (reuse its synthetic-project helpers)

**Interfaces:**
- Consumes: `ProjectTimeline.segments` from Task 2.
- Produces:
  - `public static func make(project: RecordingProject, folder: URL, previewSize: PixelSize? = nil) async throws(RenderError) -> ProjectComposition`. With `previewSize`, the render size is the output size scaled to fit inside it, with even dimensions, and never larger than the output size. `outputSize` reports the render size used.
  - `public let timeline: ProjectTimeline` on `ProjectComposition`, so the editor reads `untrimmedDuration`.
  - `public static func makeUntrimmed(project: RecordingProject, folder: URL, previewSize: PixelSize?) async throws(RenderError) -> ProjectComposition`: the same build with `trim` ignored. The editor previews the whole recording and draws the trim over it.

- [ ] **Step 1: Write the failing tests.**
  - `anExportedTrimLastsAsLongAsTheTrim`: a 4 s synthetic project with trim `1...3`. Export it, then expect the duration within one frame of 2.0 s.
  - `aTrimAcrossAPartBoundaryExportsBothSides`: two 2 s parts and trim `1.5...2.5`. Expect a 1.0 s duration. Probe the frame at 0.25 s and expect it to come from part 0's content; probe 0.75 s and expect part 1's.
  - `aPreviewSizeFitsTheOutputInsideIt`: a 6016x3384 source with `previewSize` 1200x800 gives `outputSize == 1200x676`.
  - `theEventLogFollowsTheTrim`: with a click logged at 2.0 s and trim `1...3`, expect the ring at output time 1.0 s.
- [ ] **Step 2: Run** `(cd Packages/LunettaStudio && swift test --filter ProjectExporterTests)`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Insert each `TimelineSegment` instead of each whole part: screen, audio and camera ranges all shift by `partStart`. One `StudioInstruction` covers each segment.
  - The compositor already locates through `timeline.locate`, which now includes `partStart`, so the host time stays right for the event log.
  - `makeUntrimmed` calls the same build on a copy with `trim = nil`.
- [ ] **Step 4: Run** the LunettaStudio tests. Expected: PASS, and the existing exporter tests still pass.
- [ ] **Step 5: Commit** `feat(editor): render only the trimmed range, and at preview size`.

### Task 4: Link an MP4 to its project

**Files:**
- Create: `App/Studio/ProjectLink.swift`, `App/Studio/EditorOpening.swift`
- Modify: `App/Studio/RenderQueue.swift`
- Test: `AppTests/ProjectLinkTests.swift`, `AppTests/EditorOpeningTests.swift`, `AppTests/RenderQueueTests.swift`

**Interfaces:**
- Produces:
  - `enum ProjectLink { static let attribute = "com.joaopcm.lunetta.project"; static func write(_ id: UUID, to file: URL) throws; static func read(_ file: URL) -> UUID? }`, using `setxattr`/`getxattr`. `write` throws `POSIXError` with the errno.
  - `RenderJob.linkFailure: String?`: set when the attribute can't be written. The card shows it the way it shows `compressionFailure`.
  - `enum EditorOpening { static func project(for file: URL, store: ProjectStore, settings: LunettaSettings, now: Date) throws -> RecordingProject }`:
    - The attribute names a loadable project: return it. If `output.file` differs from `file` (standardized), set `output.file = file`, save it, then return it.
    - Anything else: import the file. Create a project with `origin: .imported`, `mode: .area`, `region` set to the video's pixel bounds, and one part whose `screen` is `screen-0.mp4`, copied in with `FileManager.copyItem` (a clone on APFS). The part's `events` is an empty `events-0.jsonl`, `camera` is nil, and `screenStartHostTime` is 0. All overlays are off. `output` uses `file`, the codec and frame rate from settings, and `capsToUHD` from settings. Set `renderedAt = now`, so it isn't treated as an unrendered recording, and write the link.

- [ ] **Step 1: Write the failing tests.**
  - `theLinkRoundTripsOnAFile`.
  - `aFileWithoutTheAttributeHasNoLink`.
  - `aRenderedFileCarriesItsProjectsID`: in `RenderQueueTests`, the fake render writes the output file. After `finished()`, expect `ProjectLink.read(file) == project.id`.
  - `aMovedFileUpdatesItsProjectsOutput`: in `EditorOpeningTests`, create a project, write the link to a file, then move the file. Expect the returned and the stored `output.file` to equal the new path.
  - `anMP4WithoutAProjectIsImportedNotEditedInPlace`: a fixture MP4 without the attribute. Expect a new project with `origin == .imported` and `screen-0.mp4` in its folder, the original's bytes unchanged, and `ProjectLink.read(original) == project.id`.
  - `aLinkToAnExpiredProjectImportsAgain`: the attribute names a UUID with no folder, so expect an import.
- [ ] **Step 2: Run** `xcodegen generate && xcodebuild -scheme Lunetta -destination 'platform=macOS' test -only-testing:LunettaTests/ProjectLinkTests -only-testing:LunettaTests/EditorOpeningTests -only-testing:LunettaTests/RenderQueueTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** `RenderQueue.run` writes the link right after the project is saved as rendered. The publish replaces the file, which drops any earlier attribute, so the link has to be written after every render. On failure, set `job.linkFailure` and finish normally. `ThumbnailPresenter.follow` shows `linkFailure` in the `.done` branch the way it shows `compressionFailure`.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(editor): link each rendered MP4 to its project`.

### Task 5: Trim selection model

**Files:**
- Create: `Packages/LunettaCore/Sources/LunettaCore/Studio/TrimSelection.swift`
- Test: `Packages/LunettaCore/Tests/LunettaCoreTests/TrimSelectionTests.swift`

**Interfaces:**
- Produces: `public struct TrimSelection: Equatable, Sendable`:
  - `public init(duration: Double, frameRate: RecordingFrameRate, trim: ClosedRange<Double>?)`
  - `public private(set) var range: ClosedRange<Double>`
  - `public var minimumLength: Double { 1 / Double(frameRate.rawValue) }`: one frame, the shortest video that can exist
  - `public mutating func moveStart(to t: Double)` and `public mutating func moveEnd(to t: Double)`: clamp to `0...duration`, never closer than `minimumLength` to the other handle
  - `public var projectTrim: ClosedRange<Double>?`: nil when `range == 0...duration`, so an untouched project saves without a trim
  - `public func clampPlayhead(_ t: Double) -> Double`

- [ ] **Step 1: Write the failing tests.**
  - `handlesCantCross`: duration 10 at 60 fps; `moveEnd(to: 0)` gives `range.upperBound == 1.0/60`.
  - `handlesStayInsideTheRecording`: `moveStart(to: -3)` gives 0.
  - `anUntouchedSelectionSavesNoTrim`.
  - `aSavedTrimReopensWhereItWas`: `init(trim: 2...5)` gives `range == 2...5`.
  - `theLastFrameIsReachable`: `moveEnd(to: 10)` gives `range.upperBound == 10`.
- [ ] **Step 2: Run** `(cd Packages/LunettaCore && swift test --filter TrimSelectionTests)`. Expected: FAIL.
- [ ] **Step 3: Implement** `TrimSelection`.
- [ ] **Step 4: Run** it again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(editor): add the trim selection model`.

### Task 6: The editor window

**Files:**
- Create: `Packages/LunettaStudio/Sources/LunettaStudio/Editor/RecordingEditor.swift` (window controller), `.../Editor/TimelineView.swift`, `.../Editor/TransportBar.swift`
- Modify: `Packages/LunettaStudio/Package.swift` (link AVKit, if the target needs it listed)
- Test: `Packages/LunettaStudio/Tests/LunettaStudioTests/RecordingEditorTests.swift`

**Interfaces:**
- Consumes: `ProjectComposition.makeUntrimmed(project:folder:previewSize:)` and `.timeline` (Task 3), and `TrimSelection` (Task 5).
- Produces:
  - `@MainActor public final class RecordingEditor`
  - `public static func open(project: RecordingProject, folder: URL, on screen: NSScreen, onSave: @escaping (RecordingProject) -> Void, onClose: @escaping () -> Void) async throws(RenderError) -> RecordingEditor`
  - `public func show(on screen: NSScreen)`, `public var selection: TrimSelection { get }`, `public var isDirty: Bool { get }`, and `public func save()`
  - `TimelineView`: `public var onMoveStart: (Double) -> Void`, `onMoveEnd`, `onScrub`, `public func update(duration: Double, range: ClosedRange<Double>, playhead: Double)`

- **Layout** follows the spec sketch without the inspector, which is slice 4 onward:
  - An `AVPlayerView` with `controlsStyle = .none` on top.
  - A `TransportBar` underneath: a play/pause button, `elapsed / total` as `mm:ss`, and Save and Cancel buttons.
  - A `TimelineView` at the bottom: a track, two trim handles that dim what's outside them, and a playhead line.
- **Window size:** the output aspect fitted to 0.6 of the screen's visible frame, the same fit a pinned panel uses (`ThumbnailPresenter.pin`).
- **Preview size:** the player view's size at open times the backing scale.
- **Playback:**
  - Playback stays between the handles: `forwardPlaybackEndTime = range.upperBound`, and play from the end seeks back to the start.
  - Scrubbing seeks with zero tolerance while paused.
  - The time label shows output time inside the trim.
- **Keys:** Space plays and pauses, ⌘S saves, ⌘W closes, Esc cancels.
- **Closing with a dirty selection** asks "Discard your trim?" with Discard and Keep Editing.

- [ ] **Step 1: Write the failing tests.** Use the synthetic project helper from `ProjectExporterTests`.
  - `openingShowsTheWholeRecordingAndNoTrim`: `selection.range == 0...4` and `isDirty == false`.
  - `movingAHandleMakesTheEditorDirtyAndSaveHandsBackTheTrim`: drive `TimelineView.onMoveStart(1)`, then `save()`. Expect `onSave` to receive `trim == 1...4`.
  - `aSavedTrimReopensAtItsHandles`.
  - `aProjectMissingItsMediaRefusesToOpenAndNamesTheFile`: delete `screen-0.mp4`, then expect `open` to throw `.missingMedia(file: "screen-0.mp4")`.
- [ ] **Step 2: Run** `(cd Packages/LunettaStudio && swift test --filter RecordingEditorTests)`. Expected: FAIL.
- [ ] **Step 3: Implement** the three views and the controller.
  - Save with no changes just closes.
  - `save()` sets `project.trim = selection.projectTrim` and calls `onSave`; the caller closes the window.
- [ ] **Step 4: Run** the LunettaStudio tests. Expected: PASS. Then open a synthetic project from a test host or a scratch app on the Mac. Check that play, scrub, the handles and the time label work on a real 6K source at full speed. Note dropped preview frames, if any, in the PR.
- [ ] **Step 5: Commit** `feat(editor): add the recording editor window with trim`.

### Task 7: Save renders into the same file and uploads again

**Files:**
- Create: `App/Studio/RecordingEditing.swift`
- Modify: `App/ThumbnailPanel.swift`, `App/LunettaApp.swift`, `Packages/LunettaCore/Sources/LunettaCore/Upload/UploadHistory.swift`
- Test: `AppTests/RecordingEditingTests.swift`, `Packages/LunettaCore/Tests/LunettaCoreTests/UploadHistoryTests.swift`

**Interfaces:**
- Consumes:
  - `RecordingEditor.open` (Task 6) and `EditorOpening.project(for:...)` (Task 4)
  - `RenderQueue.enqueue` and `BucketAccess.upload(_:replacing:)` (both existing)
- Produces:
  - `UploadRecord.projectID: UUID?`: optional, so older history files decode.
  - `UploadHistory.add(_ uploaded: UploadedCapture, projectID: UUID?, at date: Date = Date())`
  - `UploadHistory.record(forProject id: UUID) -> UploadRecord?`: the newest record with that ID.
  - `ThumbnailPresenter.onUploaded` becomes `(UploadedCapture, UUID?) -> Void`, where the ID is `item.render?.project.id`.
  - `ThumbnailPresenter.rerender(_ url: URL, job: RenderJob, uploadedAs: UploadedCapture?)`:
    - If a card shows `url`, follow `job` on it. Otherwise show a new card with no thumbnail, which fills in when the render finishes, the same way `show(_:precomputedThumbnail:render:)` does.
    - Set `item.uploaded = item.uploaded ?? uploadedAs`.
    - When the job is done, release waiting actions with `isCapture: false`, so Upload after capture doesn't fire for an edit. Then, if `item.uploaded != nil`, call `upload(item, closingCard: false)`.
  - `@MainActor final class RecordingEditing`:
    - `init(store:queue:thumbnail:history:settings:)`
    - `func edit(file: URL, on screen: NSScreen)`
    - `func edit(project: RecordingProject, on screen: NSScreen)`
    - It keeps one editor per project ID and brings an open one to the front.
    - Its `onSave`: set `renderedAt = nil` and `renderFailedAt = nil`, so a quit mid-render resumes at launch; then `store.save(project)`, `queue.enqueue(project)`, and `thumbnail.rerender(project.output.file, job:, uploadedAs: history.record(forProject:).map { UploadedCapture(key:link:bucket:) })`. A record with a nil `bucket` goes up as a new object.

- [ ] **Step 1: Write the failing tests.**
  - `historyKeepsTheProjectOfAnUpload` and `anOlderHistoryFileWithoutProjectsStillLoads` (UploadHistoryTests).
  - `savingRendersIntoTheSameFile`: fake render queue. After save, expect the stored project's trim set, `renderedAt == nil`, and one job enqueued for that project's `output.file`.
  - `savingAnUploadedRecordingUploadsAgainBehindTheSameKey`: the history has a record for the project. After the job is done, expect the fake upload called with `replacing.key == record.key`.
  - `savingANeverUploadedRecordingDoesntUpload`, even with `uploadAfterCapture` on.
  - `aSecondSaveRendersAfterTheFirstAndWins`: two saves with different trims. Expect the jobs to finish in order and the last stored trim to be the second one.
  - `reuploadingToAnotherBucketReportsTheNewLink`: a fake upload returns a different key. Expect the history to gain the new record and the toast text to be `"Link changed: <new link> copied"`.
- [ ] **Step 2: Run** `xcodebuild ... -only-testing:LunettaTests/RecordingEditingTests` and the LunettaCore history tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Wire `RecordingEditing` in `AppState` next to `renders`.
  - The `onUploaded` handler compares the returned key with the replaced one to pick between the "Link copied" and "Link changed" toasts.
- [ ] **Step 4: Run** both suites. Expected: PASS.
- [ ] **Step 5: Commit** `feat(editor): save renders into the same file and uploads again behind the same link`.

### Task 8: The three ways in

**Files:**
- Modify:
  - `App/ThumbnailPanel.swift`: `Action.edit` and an Edit button on video cards
  - `App/Settings/UploadHistoryView.swift`: an Edit button on rows with a project
  - `App/Settings/SettingsView.swift`: pass the callbacks
  - `App/LunettaApp.swift`: `@NSApplicationDelegateAdaptor` and `application(_:open:)`
  - `App/Info.plist`: `CFBundleDocumentTypes`
  - `App/AccessibilityID.swift`
- Test: `AppTests/ThumbnailCardTests.swift`, `AppTests/AppSmokeTests.swift` (document type present), `UITests/UploadUITests.swift` (the Edit button shows on a row with a project)

**Interfaces:**
- Consumes: `RecordingEditing.edit(file:on:)` and `.edit(project:on:)` (Task 7).
- Produces:
  - `ThumbnailView.Action.edit`: `readsTheFile == true`, so it waits for a render in flight.
  - The video card's buttons become Copy, Upload, Save As…, Edit (SF Symbol `timeline.selection`, label "Edit").
  - `UploadHistoryView(history:bucket:canEdit: (UploadRecord) -> Bool, onEdit: (UploadRecord) -> Void)`: `canEdit` is true when `projectID` loads from the store.
  - Info.plist gets one document type: `CFBundleTypeName` "MPEG-4 movie", `LSItemContentTypes` `[public.mpeg-4]`, `CFBundleTypeRole` `Viewer` and `LSHandlerRank` `Alternate`. Lunetta shows up in Open With but never becomes the default player.

- [ ] **Step 1: Write the failing tests.**
  - `aVideoCardOffersEditAndAScreenshotCardDoesnt`.
  - `editWaitsForTheRender`: Edit pressed while the job is rendering runs after `.done`.
  - `lunettaOpensMP4sOnlyWhenAsked`: read the built app's Info.plist and assert the rank is `Alternate`.
  - A UI test where a seeded history record with a project shows `AccessibilityID.editUpload`, and one without a project doesn't.
- [ ] **Step 2: Run** the app tests and `xcodebuild -scheme LunettaUI -destination 'platform=macOS' test -only-testing:LunettaUITests/UploadUITests`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - A card `.edit` calls `editing.edit(file: item.url, on: item.screen)`.
  - A history Edit loads the project and calls `edit(project:on:)` on the screen under the pointer.
  - `application(_:open:)` calls `edit(file:on:)` for each `.mp4` URL. Lunetta is `LSUIElement`, so activate it first, or the editor opens behind Finder.
- [ ] **Step 4: Run** the same commands. Expected: PASS. On the Mac, right-click a rendered MP4 → Open With → Lunetta, and check that the editor opens on its project.
- [ ] **Step 5: Commit** `feat(editor): open the editor from the card, Upload History and Finder`.

### Task 9: Remove the filmed recording path

Only start once the cursor-while-typing fix (`fix/cursor-hidden-while-typing`) is merged and one real raw recording has been compared against a filmed one: same scripted session, durations within a frame, overlays at the same times and places (spec, Slices section). The filmed path is slice 1's only rollback, and the slice 1 acceptance checklist was skipped.

**Files:**
- Delete: `Packages/LunettaCapture/Sources/LunettaCapture/RecordingJoiner.swift`
- Modify:
  - `App/CaptureCoordinator.swift`: remove `assemble`, the `filmedFile` branch of `startPart`, the `session.parts` join, and `capturesCursor`/`excludedFromCapture` as settings-driven values
  - `App/SystemAdapters.swift`: remove `join`
  - `App/CaptureCoordinator.swift:24`, the `Recording` protocol: remove `join`
  - `Packages/LunettaCore/Sources/LunettaCore/Settings/LunettaSettings.swift`: remove `recordsRaw`
  - `AppTests/CaptureCoordinatorTests.swift`: the harness drops `recordsRaw`; filmed-path tests are deleted, or rewritten against the raw path when they test something both paths do

- [ ] **Step 1: Run** `grep -rn "recordsRaw\|RecordingJoiner\|capturesCursor\|func join(" App Packages AppTests UITests` and list each hit with what replaces it.
- [ ] **Step 2: Delete the path.** For every coordinator test that ran the filmed path, keep its behavior by pointing it at the raw path (`recordsRaw: true` today). Delete it only if it tested the join itself.
- [ ] **Step 3: Run** the grep again. Expected: no hits. Then run `xcodegen generate && xcodebuild -scheme Lunetta -destination 'platform=macOS' test` and the LunettaCore and LunettaCapture tests. Expected: PASS.
- [ ] **Step 4: Update the spec's slice 1 rollback row:** "the filmed path was removed in slice 2".
- [ ] **Step 5: Commit** `refactor(recording): remove the filmed recording path`.

---

## Decided without João (2026-11-28, full autonomy)

1. **A custom timeline, not `AVPlayerView`'s built-in trim UI.** Slice 3 adds clips, split and a frame strip to this same view, and the built-in trim can't grow into that.
2. **The preview shows the whole recording, dimming what the trim leaves out,** the way QuickTime does. Only Save renders the trimmed file.
3. **An MP4 with no project gets imported into one, as an APFS clone.** Trimming then re-encodes it through the same renderer. One pipeline instead of a passthrough special case.
4. **Save closes the editor and the render shows on the card** (an existing one, or a new one). Re-upload happens only if the file was uploaded before, never because Upload after capture is on.
5. **Lunetta registers for MP4 with `LSHandlerRank` `Alternate`,** so double-clicking a video never opens Lunetta.
6. **Removing the filmed path is the last task,** gated on the cursor fix and one real recording compared against a filmed one.

## Open questions

1. **Re-encode on save:** imported MP4s re-encode with no bitrate set, the same gap as slice 1 renders. Is that OK until slice 10's export options?
2. **"Link changed" after a bucket switch:** the old object stays in the old bucket. Should Save also delete it there, or leave it?
3. **Trim granularity:** one frame is the shortest trim. Do the handles also need I/O keys (set in and out at the playhead) in slice 2, or is that slice 3?
