import Foundation
import LunettaCore

@MainActor
struct UploadAnnouncer {
    let history: UploadHistory
    let copyLink: @MainActor (String) throws -> Void
    let toast: @MainActor (String) -> Void

    func announce(_ uploaded: UploadedCapture, replacing replaced: UploadedCapture?, projectID: UUID?) {
        history.add(uploaded, projectID: projectID)
        let link = uploaded.link.absoluteString
        let linkChanged = replaced.map { $0.link != uploaded.link } ?? false
        do {
            try copyLink(link)
            toast(linkChanged ? "Link changed: \(link) copied" : "Link copied")
        } catch {
            toast(linkChanged
                ? "Link changed to \(link), but the clipboard refused it: \(error.localizedDescription)"
                : "Uploaded, but the clipboard refused the link: \(error.localizedDescription)")
        }
    }
}
