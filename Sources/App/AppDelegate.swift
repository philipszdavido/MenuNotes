import AppKit
import SwiftUI

// MARK: - Panel & App

final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }   // lets you type
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NotePanel!
    private let store = NoteStore()
    private var hasPositionedPanel = false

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
        store.startSync()
    }

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            menu.addItem(withTitle: panel.isVisible ? "Hide Notes" : "Show Notes",
                         action: #selector(toggle), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "About MenuNotes",
                         action: #selector(showAbout), keyEquivalent: "").target = self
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

        if !hasPositionedPanel, let bw = statusItem.button?.window {
            let b = bw.frame
            var x = b.midX - panel.frame.width / 2
            var y = b.minY - panel.frame.height - 4
            if let vis = bw.screen?.visibleFrame {
                x = min(max(x, vis.minX + 8), vis.maxX - panel.frame.width - 8)
                y = min(max(y, vis.minY + 8), vis.maxY - panel.frame.height - 8)
            }
            panel.setFrameOrigin(NSPoint(x: x, y: y))
            hasPositionedPanel = true
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func setupMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About MenuNotes", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: "Quit MenuNotes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NotesTextView.pastePlainText(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }

    @objc private func showAbout() {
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
}
