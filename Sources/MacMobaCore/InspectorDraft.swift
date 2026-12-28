// The notes and tags being typed into the inspector, before they are saved.
//
// Its own type with its own tests because every rule here has lost somebody's
// text once: a draft must know which session it belongs to, must write back
// only what was changed, and must tell its own save from an edit made
// somewhere else.

import Foundation

public struct InspectorDraft: Equatable, Sendable {
    public let sessionID: String
    public private(set) var notes: String
    public private(set) var tags: String
    /// What the session is known to hold. A field counts as changed when its
    /// text MEANS something else than this, not when it is spelled
    /// differently: "prod, " and "prod" are the same tags.
    private var savedNotes: String?
    private var savedTags: [String]?

    public init(session: SessionConfig) {
        sessionID = session.id
        notes = session.notes ?? ""
        tags = SessionSearch.tagString(session.tags)
        savedNotes = Self.clean(notes: session.notes ?? "")
        savedTags = Self.clean(tags: SessionSearch.tagString(session.tags))
    }

    public var notesChanged: Bool { Self.clean(notes: notes) != savedNotes }
    public var tagsChanged: Bool { Self.clean(tags: tags) != savedTags }
    public var isUnsaved: Bool { notesChanged || tagsChanged }

    public mutating func edit(notes text: String) { notes = text }
    public mutating func edit(tags text: String) { tags = text }

    /// `session` with the changed fields written in, or nil when there is
    /// nothing to write or it is not this draft's session.
    public func applied(to session: SessionConfig) -> SessionConfig? {
        guard session.id == sessionID, isUnsaved else { return nil }
        var updated = session
        if notesChanged { updated.notes = Self.clean(notes: notes) }
        if tagsChanged { updated.tags = Self.clean(tags: tags) }
        return updated
    }

    /// Take in what the session holds now.
    ///
    /// The text is replaced only when the stored value differs from what the
    /// text already means and the user has nothing unsaved in that field. So
    /// after this draft's own save the text stays exactly as typed, trailing
    /// comma and all, while an edit made elsewhere shows up.
    public mutating func sync(with session: SessionConfig) {
        guard session.id == sessionID else { return }
        let fresh = InspectorDraft(session: session)
        if !notesChanged, fresh.savedNotes != savedNotes { notes = fresh.notes }
        if !tagsChanged, fresh.savedTags != savedTags { tags = fresh.tags }
        savedNotes = fresh.savedNotes
        savedTags = fresh.savedTags
    }

    private static func clean(notes: String) -> String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func clean(tags: String) -> [String]? {
        let list = SessionSearch.normalizedTags(tags)
        return list.isEmpty ? nil : list
    }
}

/// One inspector's drafts: the one on screen, plus any whose save failed
/// before the user moved on to another session.
public struct InspectorDrafts: Equatable, Sendable {
    public private(set) var current: InspectorDraft?
    private var parked: [String: InspectorDraft] = [:]

    public init() {}

    public var hasUnsaved: Bool { current?.isUnsaved == true || !parked.isEmpty }

    /// Show `session`. An unsaved draft of the one being left is kept.
    public mutating func select(_ session: SessionConfig?) {
        if let current, current.isUnsaved { parked[current.sessionID] = current }
        guard let session else { current = nil; return }
        var next = parked.removeValue(forKey: session.id) ?? InspectorDraft(session: session)
        next.sync(with: session)
        current = next
    }

    /// Text typed for `sessionID`. Ignored when that is no longer the session
    /// on screen: a late event from the old field must not land in the new one.
    public mutating func edit(notes text: String, for sessionID: String) {
        guard current?.sessionID == sessionID else { return }
        current?.edit(notes: text)
    }

    public mutating func edit(tags text: String, for sessionID: String) {
        guard current?.sessionID == sessionID else { return }
        current?.edit(tags: text)
    }

    /// The sessions changed, here or elsewhere. One that is missing leaves its
    /// draft alone: the list is also empty while the vault is locked.
    public mutating func sync(with sessions: [SessionConfig]) {
        for session in sessions {
            current?.sync(with: session)
            parked[session.id]?.sync(with: session)
        }
        parked = parked.filter { $0.value.isUnsaved }
    }

    /// Write everything unsaved with `write`, each to its own session. If it
    /// throws, every draft stays unsaved. `write` is not called when there is
    /// nothing to write. A draft whose session was deleted is never written.
    public mutating func save(into sessions: [SessionConfig],
                              write: ([SessionConfig]) throws -> Void) rethrows {
        var drafts = parked
        if let current { drafts[current.sessionID] = current }
        let changed = sessions.compactMap { drafts[$0.id]?.applied(to: $0) }
        guard !changed.isEmpty else { return }
        try write(changed)
        sync(with: changed)
    }

    /// Drop the text that is already saved, so a locked vault does not leave
    /// it in memory. What could not be saved is kept.
    public mutating func forgetSaved() {
        if current?.isUnsaved != true { current = nil }
    }
}
