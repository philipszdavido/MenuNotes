import AppKit
import CryptoKit
import Foundation

// MARK: - Apple Notes synchronization

enum AppleNotesSync {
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
