import AppKit
import SwiftUI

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
                Button("About Nnamdi Chidume") {
                    let alert = NSAlert()
                    alert.messageText = "MenuNotes"
                    alert.informativeText = """
                    Created by Nnamdi Chidume

                    Full-stack and mobile developer with more than nine years of experience building modern web and iOS applications.
                    """
                    alert.alertStyle = .informational
                    alert.addButton(withTitle: "View GitHub")
                    alert.addButton(withTitle: "Close")

                    if alert.runModal() == .alertFirstButtonReturn,
                       let url = URL(string: "https://github.com/philipszdavido") {
                        NSWorkspace.shared.open(url)
                    }
                }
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
