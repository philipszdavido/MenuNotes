import SwiftUI
import AppKit

// MARK: - Model & Storage

struct Note: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""          // plain text (titles, previews, search)
    var data: Data?        // archived rich text
    var updated = Date()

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
    @Published var notes: [Note] = [] { didSet { save() } }
    @Published var selectedID: UUID?
    private let url: URL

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
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered, defer: false
        )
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
