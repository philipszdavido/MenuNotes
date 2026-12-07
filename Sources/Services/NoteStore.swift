import AppKit
import Foundation
import SwiftUI

// MARK: - Note storage

final class NoteStore: ObservableObject {
    @Published var notes: [Note] = [] {
        didSet {
            save()
            if !applyingSync { scheduleSync() }
        }
    }
    @Published var selectedID: UUID?
    @Published var syncStatus = "Apple Notes sync is starting"
    @Published var syncError: String?
    private let url: URL
    private let syncQueue = DispatchQueue(label: "com.local.menunotes.notes-sync")
    private var syncTimer: Timer?
    private var syncWorkItem: DispatchWorkItem?
    private var isSyncing = false
    private var syncAgain = false
    private var applyingSync = false
    private var deletingNoteIDs = Set<UUID>()

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MenuNotes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("notes.json")
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Note].self, from: data) {
            notes = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(notes) { try? data.write(to: url, options: .atomic) }
    }

    var sorted: [Note] { notes.sorted { $0.updated > $1.updated } }

    func select(_ id: UUID?) {
        // Discard a note that was never typed into
        if let cur = selectedID, cur != id,
           let n = notes.first(where: { $0.id == cur }),
           n.appleNotesID == nil,
           n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes.removeAll { $0.id == cur }
        }
        selectedID = id
    }

    func newNote() {
        let n = Note()
        notes.append(n)
        select(n.id)
    }

    func delete(_ id: UUID) {
        guard let note = notes.first(where: { $0.id == id }),
              let appleNotesID = note.appleNotesID else {
            removeLocalNote(id)
            return
        }
        guard deletingNoteIDs.insert(id).inserted else { return }

        syncStatus = "Deleting from Apple Notes…"
        syncQueue.async {
            let result: Result<Void, Error>
            do {
                try AppleNotesSync.deleteNote(id: appleNotesID)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.deletingNoteIDs.remove(id)
                switch result {
                case .success:
                    self.removeLocalNote(id)
                    self.syncError = nil
                    self.syncStatus = "Deleted from Apple Notes"
                case .failure(let error):
                    self.syncError = error.localizedDescription
                    self.syncStatus = "Couldn't delete from Apple Notes: \(error.localizedDescription)"
                }
            }
        }
    }

    private func removeLocalNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
        if selectedID == id { selectedID = sorted.first?.id }
    }

    func attributedText(for id: UUID) -> NSAttributedString {
        guard let n = notes.first(where: { $0.id == id }) else { return NSAttributedString() }
        if let d = n.data,
           let a = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: d) {
            let text = NSMutableAttributedString(attributedString: a)
            let ns = a.string as NSString
            var location = 0
            while location < ns.length {
                let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
                if !ns.substring(with: paragraph).hasPrefix("\u{2611}\t") {
                    text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: paragraph)
                }
                location = NSMaxRange(paragraph)
            }
            return text
        }
        // Notes saved by the earlier plain-text version
        return NSAttributedString(string: n.text, attributes: [
            .font: NotesTextView.bodyFont,
            .foregroundColor: NSColor.labelColor
        ])
    }

    func update(_ id: UUID, with attr: NSAttributedString) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].text = attr.string
        notes[i].data = try? NSKeyedArchiver.archivedData(withRootObject: attr, requiringSecureCoding: true)
        notes[i].updated = Date()
    }

    func startSync() {
        guard syncTimer == nil else { return }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.syncNow()
        }
        syncNow()
    }

    func syncNow() {
        syncWorkItem?.cancel()
        guard !isSyncing else {
            syncAgain = true
            return
        }
        isSyncing = true
        syncStatus = "Syncing with Apple Notes…"
        let snapshot = notes

        syncQueue.async {
            let result: Result<AppleNotesSync.Result, Error>
            do {
                result = .success(try AppleNotesSync.synchronize(snapshot))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                self.finishSync(result, snapshot: snapshot)
            }
        }
    }

    private func scheduleSync() {
        syncWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.syncNow() }
        syncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func finishSync(_ result: Result<AppleNotesSync.Result, Error>, snapshot: [Note]) {
        isSyncing = false
        switch result {
        case .success(let syncResult):
            var merged = notes
            let snapshotByID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
            for synced in syncResult.notes {
                guard let original = snapshotByID[synced.id] else {
                    if !merged.contains(where: { $0.id == synced.id }) { merged.append(synced) }
                    continue
                }
                guard let index = merged.firstIndex(where: { $0.id == synced.id }) else { continue }
                if merged[index].text == original.text, merged[index].data == original.data {
                    merged[index] = synced
                } else {
                    merged[index].appleNotesID = synced.appleNotesID
                    merged[index].syncedTextHash = synced.syncedTextHash
                    merged[index].syncedContentHash = synced.syncedContentHash
                }
            }
            applyingSync = true
            notes = merged
            applyingSync = false
            syncError = nil
            var status = "Synced with Apple Notes"
            if syncResult.conflicts > 0 {
                status += " · \(syncResult.conflicts) conflict "
                status += syncResult.conflicts == 1 ? "copy" : "copies"
            }
            if syncResult.protectedNotes > 0 {
                status += " · \(syncResult.protectedNotes) locked note"
                if syncResult.protectedNotes != 1 { status += "s" }
                status += " skipped"
            }
            if syncResult.attachmentEdits > 0 {
                status += " · \(syncResult.attachmentEdits) attachment note edit"
                if syncResult.attachmentEdits != 1 { status += "s" }
                status += " kept local"
            }
            if syncResult.missingNotes > 0 {
                status += " · \(syncResult.missingNotes) deleted remotely; local copy restored"
            }
            syncStatus = status
        case .failure(let error):
            let message = error.localizedDescription
            syncError = message
            syncStatus = "Apple Notes sync failed: \(message)"
        }

        if syncAgain {
            syncAgain = false
            syncNow()
        }
    }
}
