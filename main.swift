import SwiftUI
import AppKit
import CryptoKit

// MARK: - Model & Storage

struct Note: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""          // plain text (titles, previews, search)
    var data: Data?        // archived rich text
    var updated = Date()
    var appleNotesID: String?
    var syncedTextHash: String?
    var syncedContentHash: String?

    private var lines: [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { l -> String in
                // hide list markers in previews
                if let f = l.unicodeScalars.first, ["\u{2022}", "\u{2013}", "\u{2610}", "\u{2611}"].contains(String(f)) {
                    return String(l.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return l
            }
    }
    var title: String { lines.first ?? "New Note" }
    var preview: String { lines.dropFirst().first ?? "No additional text" }
}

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

private enum AppleNotesSync {
    struct Result {
        var notes: [Note]
        var conflicts = 0
        var protectedNotes = 0
        var attachmentEdits = 0
        var missingNotes = 0
    }

    private struct RemoteNote {
        let id: String
        let name: String
        let text: String
        let hasAttachments: Bool
        let isProtected: Bool
    }

    static func synchronize(_ originalNotes: [Note]) throws -> Result {
        let remoteNotes = try fetchNotes()
        let remoteByID = Dictionary(uniqueKeysWithValues: remoteNotes.map { ($0.id, $0) })
        var result = Result(notes: originalNotes)
        result.protectedNotes = remoteNotes.filter(\.isProtected).count
        var linkedIDs = Set<String>()

        for index in result.notes.indices {
            guard let remoteID = result.notes[index].appleNotesID else { continue }
            linkedIDs.insert(remoteID)
            guard let remote = remoteByID[remoteID] else {
                result.missingNotes += 1
                result.notes[index].appleNotesID = nil
                result.notes[index].syncedTextHash = nil
                result.notes[index].syncedContentHash = nil
                continue
            }
            guard !remote.isProtected else { continue }

            let localTextHash = hash(result.notes[index].text)
            let localContentHash = contentHash(result.notes[index])
            let remoteHash = hash(remote.text)
            guard let baseline = result.notes[index].syncedTextHash else {
                result.notes[index].syncedTextHash = remoteHash
                result.notes[index].syncedContentHash = localContentHash
                continue
            }

            let localChanged = localContentHash != result.notes[index].syncedContentHash
            let remoteChanged = remoteHash != baseline
            if remoteChanged && !localChanged {
                result.notes[index].text = remote.text
                result.notes[index].data = nil
                result.notes[index].updated = Date()
                result.notes[index].syncedTextHash = remoteHash
                result.notes[index].syncedContentHash = contentHash(result.notes[index])
            } else if localChanged && !remoteChanged {
                if remote.hasAttachments {
                    result.attachmentEdits += 1
                } else {
                    try updateNote(id: remoteID, note: result.notes[index])
                    result.notes[index].syncedTextHash = localTextHash
                    result.notes[index].syncedContentHash = localContentHash
                }
            } else if localChanged && remoteChanged {
                if localTextHash == remoteHash {
                    if remote.hasAttachments {
                        result.attachmentEdits += 1
                    } else {
                        try updateNote(id: remoteID, note: result.notes[index])
                        result.notes[index].syncedTextHash = remoteHash
                        result.notes[index].syncedContentHash = localContentHash
                    }
                    continue
                }

                var conflict = result.notes[index]
                conflict.id = UUID()
                conflict.appleNotesID = nil
                conflict.syncedTextHash = nil
                conflict.syncedContentHash = nil
                conflict.data = nil
                conflict.text = "Conflict copy — \(remote.name)\n\n" + conflict.text
                conflict.updated = Date()
                result.notes.append(conflict)
                result.conflicts += 1

                result.notes[index].text = remote.text
                result.notes[index].data = nil
                result.notes[index].updated = Date()
                result.notes[index].syncedTextHash = remoteHash
                result.notes[index].syncedContentHash = contentHash(result.notes[index])
            }
        }

        for remote in remoteNotes where !remote.isProtected && !linkedIDs.contains(remote.id) {
            let imported = Note(
                text: remote.text,
                updated: Date(),
                appleNotesID: remote.id,
                syncedTextHash: hash(remote.text),
                syncedContentHash: contentHash(Note(text: remote.text))
            )
            result.notes.append(imported)
            linkedIDs.insert(remote.id)
        }

        for index in result.notes.indices where result.notes[index].appleNotesID == nil {
            let textHash = hash(result.notes[index].text)
            let contentHash = contentHash(result.notes[index])
            let newID = try createNote(note: result.notes[index])
            result.notes[index].appleNotesID = newID
            result.notes[index].syncedTextHash = textHash
            result.notes[index].syncedContentHash = contentHash
        }

        return result
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func contentHash(_ note: Note) -> String {
        var content = Data(note.text.utf8)
        content.append(0)
        if let data = note.data { content.append(data) }
        return SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
    }

    private static func fetchNotes() throws -> [RemoteNote] {
        let source = """
        using terms from application "Notes"
        on collectNotes(theFolder)
            set rows to {}
            repeat with currentNote in notes of theFolder
                set noteID to id of currentNote as text
                set noteName to name of currentNote as text
                set protectedFlag to password protected of currentNote
                if protectedFlag then
                    set end of rows to {noteID, noteName, "", false, true}
                else
                    set noteText to plaintext of currentNote as text
                    set hasFiles to (count of attachments of currentNote) > 0
                    set end of rows to {noteID, noteName, noteText, hasFiles, false}
                end if
            end repeat
            repeat with childFolder in folders of theFolder
                if name of childFolder is not "Recently Deleted" then
                    set rows to rows & my collectNotes(childFolder)
                end if
            end repeat
            return rows
        end collectNotes

        tell application id "com.apple.Notes"
            set allRows to {}
            repeat with currentAccount in accounts
                repeat with currentFolder in folders of currentAccount
                    if name of currentFolder is not "Recently Deleted" then
                        set allRows to allRows & my collectNotes(currentFolder)
                    end if
                end repeat
            end repeat
            return allRows
        end tell
        end using terms from
        """
        let descriptor = try execute(source)
        var notes: [RemoteNote] = []
        guard descriptor.numberOfItems > 0 else { return notes }
        for rowIndex in 1...descriptor.numberOfItems {
            guard let row = descriptor.atIndex(rowIndex), row.numberOfItems == 5,
                  let id = row.atIndex(1)?.stringValue,
                  let name = row.atIndex(2)?.stringValue,
                  let text = row.atIndex(3)?.stringValue,
                  let attachments = row.atIndex(4),
                  let protected = row.atIndex(5) else {
                throw SyncError.invalidResponse
            }
            notes.append(RemoteNote(
                id: id,
                name: name,
                text: text,
                hasAttachments: attachments.booleanValue,
                isProtected: protected.booleanValue
            ))
        }
        return notes
    }

    private static func createNote(note: Note) throws -> String {
        let encodedBody = Data(html(for: note).utf8).base64EncodedString()
        let source = """
        using terms from application "Notes"
        on decodePayload(encodedValue)
            return do shell script "/usr/bin/printf '%s' " & quoted form of encodedValue & " | /usr/bin/base64 -D"
        end decodePayload

        tell application id "com.apple.Notes"
            set noteBody to my decodePayload("\(encodedBody)")
            set createdNote to make new note at default folder of default account with properties {body:noteBody}
            return id of createdNote as text
        end tell
        end using terms from
        """
        guard let id = try execute(source).stringValue, !id.isEmpty else {
            throw SyncError.invalidResponse
        }
        return id
    }

    private static func updateNote(id: String, note: Note) throws {
        let encodedID = Data(id.utf8).base64EncodedString()
        let encodedBody = Data(html(for: note).utf8).base64EncodedString()
        let source = """
        using terms from application "Notes"
        on decodePayload(encodedValue)
            return do shell script "/usr/bin/printf '%s' " & quoted form of encodedValue & " | /usr/bin/base64 -D"
        end decodePayload

        on updateNoteInFolder(theFolder, targetID, noteBody)
            repeat with currentNote in notes of theFolder
                if (id of currentNote as text) is targetID then
                    set body of currentNote to noteBody
                    return true
                end if
            end repeat
            repeat with childFolder in folders of theFolder
                if my updateNoteInFolder(childFolder, targetID, noteBody) then return true
            end repeat
            return false
        end updateNoteInFolder

        tell application id "com.apple.Notes"
            set targetID to my decodePayload("\(encodedID)")
            set noteBody to my decodePayload("\(encodedBody)")
            repeat with currentAccount in accounts
                repeat with currentFolder in folders of currentAccount
                    if my updateNoteInFolder(currentFolder, targetID, noteBody) then return targetID
                end repeat
            end repeat
            error "The linked note could not be found in Apple Notes."
        end tell
        end using terms from
        """
        _ = try execute(source)
    }

    static func deleteNote(id: String) throws {
        let encodedID = Data(id.utf8).base64EncodedString()
        let source = """
        using terms from application "Notes"
        on decodePayload(encodedValue)
            return do shell script "/usr/bin/printf '%s' " & quoted form of encodedValue & " | /usr/bin/base64 -D"
        end decodePayload

        on deleteNoteInFolder(theFolder, targetID)
            repeat with currentNote in notes of theFolder
                if (id of currentNote as text) is targetID then
                    delete currentNote
                    return true
                end if
            end repeat
            repeat with childFolder in folders of theFolder
                if my deleteNoteInFolder(childFolder, targetID) then return true
            end repeat
            return false
        end deleteNoteInFolder

        tell application id "com.apple.Notes"
            set targetID to my decodePayload("\(encodedID)")
            repeat with currentAccount in accounts
                repeat with currentFolder in folders of currentAccount
                    if my deleteNoteInFolder(currentFolder, targetID) then return true
                end repeat
            end repeat
            error "The linked note could not be found in Apple Notes."
        end tell
        end using terms from
        """
        _ = try execute(source)
    }

    private static func html(for note: Note) -> String {
        if let data = note.data,
           let attributed = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data),
           attributed.length > 0 {
            let export = NSMutableAttributedString(attributedString: attributed)
            let fullRange = NSRange(location: 0, length: export.length)
            export.removeAttribute(.foregroundColor, range: fullRange)
            export.removeAttribute(.backgroundColor, range: fullRange)
            if let htmlData = try? export.data(
                from: fullRange,
                documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
            ), let html = String(data: htmlData, encoding: .utf8) {
                return html
            }
        }

        return plainTextHTML(note.text)
    }

    private static func plainTextHTML(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
        let lines = escaped.components(separatedBy: .newlines)
            .map { "<div>\($0.isEmpty ? "<br>" : $0)</div>" }
            .joined()
        return "<html><head><meta charset=\"utf-8\"></head><body>\(lines)</body></html>"
    }

    private static func execute(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw SyncError.scriptCouldNotCompile }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String
            throw SyncError.appleScript(message ?? "Apple Notes automation failed.")
        }
        return result
    }

    private enum SyncError: LocalizedError {
        case invalidResponse
        case scriptCouldNotCompile
        case appleScript(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                return "Apple Notes returned an unexpected response."
            case .scriptCouldNotCompile:
                return "The Apple Notes sync script could not be compiled."
            case .appleScript(let message):
                return message
            }
        }
    }
}

// MARK: - Rich text view (Apple Notes–style behavior)

enum ListKind { case bullet, dash, number, check }

final class NotesTextView: NSTextView {
    static let bodyFont = NSFont.systemFont(ofSize: 14)
    static let titleFont = NSFont.systemFont(ofSize: 24, weight: .bold)
    static let headingFont = NSFont.systemFont(ofSize: 19, weight: .bold)
    static let subheadingFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
    static let monoFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    // ---- Title: the first line is always styled as the note's title ----

    private func firstLineEnd(_ ns: NSString) -> Int {
        let r = ns.paragraphRange(for: NSRange(location: 0, length: 0))
        var end = NSMaxRange(r)
        if end > 0, ns.character(at: end - 1) == 10 { end -= 1 }
        return end
    }

    func normalizeTitle() {
        guard let storage = textStorage else { return }
        let ns = storage.string as NSString
        let end = firstLineEnd(ns)
        if end > 0 {
            let r = NSRange(location: 0, length: end)
            var ok = true
            storage.enumerateAttribute(.font, in: r, options: []) { v, _, stop in
                if let f = v as? NSFont, f.pointSize == Self.titleFont.pointSize,
                   f.fontDescriptor.symbolicTraits.contains(.bold) { return }
                ok = false; stop.pointee = true
            }
            if !ok { storage.addAttribute(.font, value: Self.titleFont, range: r) }
        }
        fixTypingAttributes()
    }

    func fixTypingAttributes() {
        let ns = string as NSString
        let end = firstLineEnd(ns)
        if selectedRange().location <= end {
            typingAttributes[.font] = Self.titleFont
        } else if let f = typingAttributes[.font] as? NSFont, f.pointSize == Self.titleFont.pointSize {
            typingAttributes[.font] = Self.bodyFont
        }
    }

    // ---- Paragraph styles: Heading / Subheading / Body / Monospaced ----

    func setBlockFont(_ font: NSFont) {
        guard let storage = textStorage else { return }
        let ns = string as NSString
        let para = ns.paragraphRange(for: selectedRange())
        if para.length > 0, shouldChangeText(in: para, replacementString: nil) {
            storage.beginEditing()
            storage.addAttribute(.font, value: font, range: para)
            storage.endEditing()
            didChangeText()
        }
        typingAttributes[.font] = font
    }

    // ---- Inline formatting ----

    func toggleTrait(_ trait: NSFontTraitMask) {
        guard let storage = textStorage else { return }
        let fm = NSFontManager.shared
        let range = selectedRange()
        if range.length == 0 {
            let f = (typingAttributes[.font] as? NSFont) ?? Self.bodyFont
            typingAttributes[.font] = fm.traits(of: f).contains(trait)
                ? fm.convert(f, toNotHaveTrait: trait) : fm.convert(f, toHaveTrait: trait)
            return
        }
        let first = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont) ?? Self.bodyFont
        let has = fm.traits(of: first).contains(trait)
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range, options: []) { value, r, _ in
            let f = (value as? NSFont) ?? Self.bodyFont
            let nf = has ? fm.convert(f, toNotHaveTrait: trait) : fm.convert(f, toHaveTrait: trait)
            storage.addAttribute(.font, value: nf, range: r)
        }
        storage.endEditing()
        didChangeText()
    }

    func toggleAttribute(_ key: NSAttributedString.Key) {
        guard let storage = textStorage else { return }
        let on = NSUnderlineStyle.single.rawValue
        let range = selectedRange()
        if range.length == 0 {
            if (typingAttributes[key] as? Int ?? 0) != 0 { typingAttributes[key] = nil }
            else { typingAttributes[key] = on }
            return
        }
        let has = ((storage.attribute(key, at: range.location, effectiveRange: nil) as? Int) ?? 0) != 0
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        if has { storage.removeAttribute(key, range: range) }
        else { storage.addAttribute(key, value: on, range: range) }
        storage.endEditing()
        didChangeText()
    }

    func toggleBold() { toggleTrait(.boldFontMask) }
    func toggleItalic() { toggleTrait(.italicFontMask) }
    func toggleUnderline() { toggleAttribute(.underlineStyle) }
    func toggleStrikethrough() { toggleAttribute(.strikethroughStyle) }

    // ---- Lists: bulleted, dashed, numbered, checklist ----

    static func listStyle() -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
        p.defaultTabInterval = 22
        p.headIndent = 22
        p.firstLineHeadIndent = 0
        return p
    }

    private func marker(_ kind: ListKind, _ n: Int = 1) -> String {
        switch kind {
        case .bullet: return "\u{2022}\t"
        case .dash:   return "\u{2013}\t"
        case .check:  return "\u{2610}\t"
        case .number: return "\(n).\t"
        }
    }

    private func listPrefix(_ line: String) -> (kind: ListKind, length: Int)? {
        let u = Array(line.utf16)
        if u.count >= 2, u[1] == 9 {
            switch u[0] {
            case 0x2022: return (.bullet, 2)
            case 0x2013: return (.dash, 2)
            case 0x2610, 0x2611: return (.check, 2)
            default: break
            }
        }
        var i = 0
        while i < u.count, u[i] >= 48, u[i] <= 57 { i += 1 }
        if i > 0, i + 1 < u.count, u[i] == 46, u[i + 1] == 9 { return (.number, i + 2) }
        return nil
    }

    func toggleList(_ kind: ListKind) {
        guard let storage = textStorage else { return }
        let ns = string as NSString
        let oldSel = selectedRange()
        let selPara = ns.paragraphRange(for: oldSel)

        var ranges: [NSRange] = []
        var loc = selPara.location
        repeat {
            let r = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            ranges.append(r)
            loc = NSMaxRange(r)
        } while loc < NSMaxRange(selPara)

        let all = ranges.allSatisfy { listPrefix(ns.substring(with: $0))?.kind == kind }
        guard shouldChangeText(in: selPara, replacementString: nil) else { return }

        storage.beginEditing()
        var net = 0
        for (i, r) in ranges.enumerated().reversed() {
            let font = (r.length > 0 ? storage.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont : nil)
                ?? (typingAttributes[.font] as? NSFont) ?? Self.bodyFont
            var len = r.length
            var removed = 0
            if let e = listPrefix(ns.substring(with: r)) {
                storage.deleteCharacters(in: NSRange(location: r.location, length: e.length))
                len -= e.length
                removed = e.length
                if e.kind == .check, len > 0 {
                    let rest = NSRange(location: r.location, length: len)
                    storage.removeAttribute(.strikethroughStyle, range: rest)
                    storage.removeAttribute(.foregroundColor, range: rest)
                }
            }
            var added = 0
            if all {
                if len > 0 {
                    storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default,
                                         range: NSRange(location: r.location, length: len))
                }
            } else {
                let m = marker(kind, i + 1)
                storage.insert(NSAttributedString(string: m, attributes: [.font: font, .paragraphStyle: Self.listStyle()]),
                               at: r.location)
                added = (m as NSString).length
                storage.addAttribute(.paragraphStyle, value: Self.listStyle(),
                                     range: NSRange(location: r.location, length: len + added))
            }
            if i == 0 { net = added - removed }
        }
        storage.endEditing()
        didChangeText()

        if oldSel.length == 0 && ranges.count == 1 {
            let newLoc = max(oldSel.location + net, ranges[0].location)
            setSelectedRange(NSRange(location: min(newLoc, storage.length), length: 0))
        }
        typingAttributes[.paragraphStyle] = all ? NSParagraphStyle.default : Self.listStyle()
        typingAttributes[.strikethroughStyle] = nil
        typingAttributes[.foregroundColor] = nil
    }

    /// Return key: continue the list, or end it when the item is empty.
    func handleReturn() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, let storage = textStorage else { return false }
        let ns = string as NSString
        let para = ns.paragraphRange(for: sel)
        let line = ns.substring(with: para)
        guard let p = listPrefix(line), sel.location >= para.location + p.length else { return false }

        let content = line.trimmingCharacters(in: .newlines)
        if (content as NSString).length <= p.length {
            let markerRange = NSRange(location: para.location, length: p.length)
            if shouldChangeText(in: markerRange, replacementString: "") {
                storage.beginEditing()
                storage.deleteCharacters(in: markerRange)
                let rest = NSRange(location: para.location, length: para.length - p.length)
                if rest.length > 0 {
                    storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: rest)
                }
                storage.endEditing()
                didChangeText()
                setSelectedRange(NSRange(location: para.location, length: 0))
            }
            typingAttributes[.paragraphStyle] = NSParagraphStyle.default
            return true
        }

        var n = 1
        if p.kind == .number { n = (Int(line.prefix(while: { $0.isNumber })) ?? 0) + 1 }
        if p.kind == .check {
            typingAttributes[.strikethroughStyle] = nil
            typingAttributes[.foregroundColor] = nil
        }
        insertText("\n" + marker(p.kind, n), replacementRange: sel)
        return true
    }

    // ---- Click a checkbox to tick it ----

    override func mouseDown(with event: NSEvent) {
        if toggleCheckbox(at: convert(event.locationInWindow, from: nil)) { return }
        super.mouseDown(with: event)
    }

    private func toggleCheckbox(at point: NSPoint) -> Bool {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage,
              storage.length > 0 else { return false }
        let o = textContainerOrigin
        let p = NSPoint(x: point.x - o.x, y: point.y - o.y)
        guard p.x >= 0, p.x < 22 else { return false }

        let glyph = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: nil)
        let rect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard p.y >= rect.minY, p.y <= rect.maxY else { return false }

        let idx = lm.characterIndexForGlyph(at: glyph)
        let ns = storage.string as NSString
        guard idx + 1 < ns.length else { return false }
        let para = ns.paragraphRange(for: NSRange(location: idx, length: 0))
        guard para.location == idx else { return false }
        let c = ns.character(at: idx)
        guard c == 0x2610 || c == 0x2611, ns.character(at: idx + 1) == 9 else { return false }

        let nowChecked = (c == 0x2610)
        var end = NSMaxRange(para)
        if end > idx, ns.character(at: end - 1) == 10 { end -= 1 }
        let rest = NSRange(location: idx + 2, length: max(0, end - (idx + 2)))

        guard shouldChangeText(in: NSRange(location: idx, length: max(1, end - idx)), replacementString: nil) else { return true }
        storage.beginEditing()
        let attrs = storage.attributes(at: idx, effectiveRange: nil)
        storage.replaceCharacters(in: NSRange(location: idx, length: 1),
                                  with: NSAttributedString(string: nowChecked ? "\u{2611}" : "\u{2610}", attributes: attrs))
        if rest.length > 0 {
            if nowChecked {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                       .foregroundColor: NSColor.secondaryLabelColor], range: rest)
            } else {
                storage.removeAttribute(.strikethroughStyle, range: rest)
                storage.removeAttribute(.foregroundColor, range: rest)
            }
        }
        storage.endEditing()
        didChangeText()
        return true
    }

    // ---- Keyboard shortcuts (handled here so they work in a non-activating panel) ----

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        if flags == .command {
            switch key {
            case "b": toggleBold(); return true
            case "i": toggleItalic(); return true
            case "u": toggleUnderline(); return true
            case "c": copy(nil); return true
            case "x": cut(nil); return true
            case "v": pasteAsPlainText(nil); return true
            case "a": selectAll(nil); return true
            case "z": undoManager?.undo(); return true
            default: break
            }
        } else if flags == [.command, .shift] {
            switch key {
            case "z": undoManager?.redo(); return true
            case "l": toggleList(.check); return true
            case "x": toggleStrikethrough(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class EditorController: ObservableObject {
    weak var textView: NotesTextView?
    func run(_ block: (NotesTextView) -> Void) {
        guard let tv = textView else { return }
        block(tv)
        tv.window?.makeFirstResponder(tv)
    }
}

struct RichEditor: NSViewRepresentable {
    let id: UUID
    let store: NoteStore
    let controller: EditorController

    func makeCoordinator() -> Coordinator { Coordinator(id: id, store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)

        let tv = NotesTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: tc)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = true
        tv.allowsUndo = true
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.textColor = .labelColor
        tv.importsGraphics = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 14, height: 10)

        storage.setAttributedString(store.attributedText(for: id))
        tv.typingAttributes = [
            .font: NotesTextView.bodyFont,
            .foregroundColor: NSColor.labelColor
        ]
        tv.normalizeTitle()
        tv.delegate = context.coordinator
        controller.textView = tv

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = tv

        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}

    final class Coordinator: NSObject, NSTextViewDelegate {
        let id: UUID
        let store: NoteStore
        init(id: UUID, store: NoteStore) { self.id = id; self.store = store }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView else { return }
            tv.normalizeTitle()
            store.update(id, with: tv.attributedString())
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? NotesTextView)?.fixTypingAttributes()
        }

        func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard sel == #selector(NSResponder.insertNewline(_:)),
                  let tv = textView as? NotesTextView else { return false }
            return tv.handleReturn()
        }
    }
}

// MARK: - UI

struct RootView: View {
    @ObservedObject var store: NoteStore
    var hide: () -> Void
    @StateObject private var editor = EditorController()
    @State private var query = ""

    private let notesYellow = Color(red: 1.0, green: 0.80, blue: 0.0)

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            detail.frame(maxWidth: .infinity)
        }
        .frame(minWidth: 560, minHeight: 360)
        .background(.regularMaterial)
        .onAppear { if store.selectedID == nil { store.select(store.sorted.first?.id) } }
    }

    // MARK: Sidebar

    private var filtered: [Note] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? store.sorted : store.sorted.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $query).textFieldStyle(.plain)
            }
            .padding(7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
            .padding(10)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filtered) { note in row(note) }
                }
                .padding(.horizontal, 8)
            }
        }
        .background(Color.primary.opacity(0.03))
    }

    private func dateLabel(_ d: Date) -> String {
        Calendar.current.isDateInToday(d)
            ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(date: .numeric, time: .omitted)
    }

    private func row(_ note: Note) -> some View {
        let selected = note.id == store.selectedID
        return VStack(alignment: .leading, spacing: 2) {
            Text(note.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 6) {
                Text(dateLabel(note.updated))
                Text(note.preview).lineLimit(1)
                    .foregroundStyle(selected ? Color.black.opacity(0.55) : Color.secondary)
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(selected ? Color.black : Color.primary)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? notesYellow : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { store.select(note.id) }
        .contextMenu { Button("Delete") { store.delete(note.id) } }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let id = store.selectedID, let note = store.notes.first(where: { $0.id == id }) {
                Text(note.updated.formatted(date: .long, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 8)
                RichEditor(id: id, store: store, controller: editor).id(id)
            } else {
                Spacer()
                Text("No Note Selected").foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func iconButton(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name) }
            .buttonStyle(.plain).help(help)
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Text(store.syncStatus)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 130, alignment: .leading)
                .foregroundStyle(store.syncError == nil ? Color.secondary : Color.red)
                .help(store.syncStatus)

            iconButton("arrow.triangle.2.circlepath", help: "Sync with Apple Notes") {
                store.syncNow()
            }

            Menu {
                Button("Heading") { editor.run { $0.setBlockFont(NotesTextView.headingFont) } }
                Button("Subheading") { editor.run { $0.setBlockFont(NotesTextView.subheadingFont) } }
                Button("Body") { editor.run { $0.setBlockFont(NotesTextView.bodyFont) } }
                Button("Monospaced") { editor.run { $0.setBlockFont(NotesTextView.monoFont) } }
                Divider()
                Button("Bold") { editor.run { $0.toggleBold() } }
                Button("Italic") { editor.run { $0.toggleItalic() } }
                Button("Underline") { editor.run { $0.toggleUnderline() } }
                Button("Strikethrough") { editor.run { $0.toggleStrikethrough() } }
                Divider()
                Button("Bulleted List") { editor.run { $0.toggleList(.bullet) } }
                Button("Dashed List") { editor.run { $0.toggleList(.dash) } }
                Button("Numbered List") { editor.run { $0.toggleList(.number) } }
            } label: {
                Text("Aa").font(.system(size: 14, weight: .medium))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Format")

            iconButton("checklist", help: "Checklist") { editor.run { $0.toggleList(.check) } }
            iconButton("list.bullet", help: "Bulleted list") { editor.run { $0.toggleList(.bullet) } }

            Spacer()

            if let id = store.selectedID {
                iconButton("trash", help: "Delete note") { store.delete(id) }
            }
            iconButton("square.and.pencil", help: "New note") { store.newNote() }
            iconButton("minus.circle", help: "Minimize", action: hide)
            Menu {
                Button("Quit MenuNotes") { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize().help("More")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 12)
        .frame(height: 40)
    }
}

// MARK: - Panel & App

final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }   // lets you type
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NotePanel!
    private let store = NoteStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Notes")
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Non-activating panel: typing works WITHOUT activating the app,
        // so macOS never yanks you back to the app's "home" Space.
        panel = NotePanel(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled, .nonactivatingPanel, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "MenuNotes"
        panel.minSize = NSSize(width: 560, height: 360)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false          // stays when you click elsewhere
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true // drag it around by its background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: RootView(store: store, hide: { [weak self] in self?.panel.orderOut(nil) }))
        host.wantsLayer = true
        host.layer?.cornerRadius = 12
        host.layer?.masksToBounds = true
        panel.contentView = host
        store.startSync()
    }

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            menu.addItem(withTitle: panel.isVisible ? "Hide Notes" : "Show Notes",
                         action: #selector(toggle), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit MenuNotes",
                         action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            toggle()
        }
    }

    @objc private func toggle() {
        if panel.isVisible { panel.orderOut(nil); return }

        if let bw = statusItem.button?.window {
            let b = bw.frame
            var x = b.midX - panel.frame.width / 2
            let y = b.minY - panel.frame.height - 4
            if let vis = bw.screen?.visibleFrame {
                x = min(max(x, vis.minX + 8), vis.maxX - panel.frame.width - 8)
            }
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func setupMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Quit MenuNotes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
