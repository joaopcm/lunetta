import Foundation
import LunettaCore

@MainActor
struct UploadAnnouncer {
    let history: UploadHistory
    let copyLink: @MainActor (String) throws -> Void
    let toast: @MainActor (String) -> Void

    /// A `resumedEdit` goes up at a launch long after its save, when the clipboard holds something newer, so it leaves
    /// the clipboard alone.
    func announce(_ uploaded: UploadedCapture, replacingLink replacedLink: URL?, projectID: UUID?, resumedEdit: URL? = nil) {
        history.add(uploaded, projectID: projectID)
        let link = uploaded.link.absoluteString
        let linkChanged = replacedLink.map { $0 != uploaded.link } ?? false
        if let resumedEdit {
            let name = resumedEdit.lastPathComponent
            return toast(linkChanged ? "Uploaded the edit of \(name) to a new link: \(link)" : "Uploaded the edit of \(name)")
        }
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
