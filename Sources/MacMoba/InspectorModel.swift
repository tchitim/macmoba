// Owns one window's inspector drafts, and decides when they are saved.
//
// Held by WindowState rather than by the view, so that what was typed can
// still be saved after the inspector, or the window, is gone from the screen.
// Its own observable object so that a keystroke redraws two fields and not the
// whole window.

import Combine
import Foundation
import MacMobaCore

@MainActor
final class InspectorModel: ObservableObject {
    @Published private(set) var drafts = InspectorDrafts()

    /// Unowned for the same reason as in WindowState.
    private unowned let app: AppState
    private var selectedID: String?
    private var pendingSave: DispatchWorkItem?
    private var dataObservation: AnyCancellable?

    init(app: AppState) {
        self.app = app
        // Delivers the new value while `app.data` still holds the old one, so
        // only the value passed in may be used here.
        dataObservation = app.$data.sink { [weak self] data in
            MainActor.assumeIsolated { self?.dataChanged(data.sessions) }
        }
    }

    /// Save what was typed for the session being left, then show the new one.
    func select(_ id: String?) {
        saveNow()
        selectedID = id
        drafts.select(app.data.sessions.first { $0.id == id })
    }

    func edit(notes: String, for sessionID: String) {
        guard drafts.current?.sessionID == sessionID, drafts.current?.notes != notes else { return }
        drafts.edit(notes: notes, for: sessionID)
        scheduleSave()
    }

    func edit(tags: String, for sessionID: String) {
        guard drafts.current?.sessionID == sessionID, drafts.current?.tags != tags else { return }
        drafts.edit(tags: tags, for: sessionID)
        scheduleSave()
    }

    /// Never writes while the vault is locked. A failed write is reported and
    /// the text stays unsaved, to be tried again at the next save.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard app.unlocked, drafts.hasUnsaved else { return }
        // On a copy: the write publishes `app.data`, which comes back into
        // `dataChanged` while this is still running.
        var updated = drafts
        do {
            try updated.save(into: app.data.sessions) { try app.saveSessionEdits($0) }
            drafts = updated
        } catch {
            app.lastError = "Could not save the notes and tags: \(error)"
        }
    }

    /// Called once the drafts have been saved, just before the vault locks.
    func forgetSaved() { drafts.forgetSaved() }

    private func dataChanged(_ sessions: [SessionConfig]) {
        var updated = drafts
        updated.sync(with: sessions)
        // Nothing on screen yet for the selected session: the vault was just
        // unlocked, or the session has only now been added.
        if updated.current?.sessionID != selectedID,
           let session = sessions.first(where: { $0.id == selectedID }) {
            updated.select(session)
        }
        if updated != drafts { drafts = updated }
        // Text left over from a failed save gets another chance.
        if drafts.hasUnsaved, pendingSave == nil { scheduleSave() }
    }

    /// 0.8 s after typing stops: live enough to feel in place, without an
    /// encrypt-and-write per keystroke.
    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
}
