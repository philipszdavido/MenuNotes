import AppKit
import SwiftUI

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

    @objc func pastePlainText(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let pastedText = NSAttributedString(
            string: text,
            attributes: [.font: Self.bodyFont, .foregroundColor: NSColor.labelColor]
        )
        insertText(pastedText, replacementRange: selectedRange())
    }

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
            case "v": pastePlainText(nil); return true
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
