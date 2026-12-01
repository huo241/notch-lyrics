//
//  SettingsWindowController.swift
//  Notch Lyrics
//
//  Created by Alexander on 2025-06-14.
//

import AppKit
import SwiftUI
import Defaults
import Combine
import Sparkle

class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private var updaterController: SPUStandardUpdaterController?
    private var outsideClickMonitor: Any?
    private var backgroundCancellable: AnyCancellable?
    
    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        
        super.init(window: window)
        
        setupWindow()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func setUpdaterController(_ controller: SPUStandardUpdaterController) {
        self.updaterController = controller
        // Recreate the content view with the proper updater controller
        setupWindow()
    }
    
    private func setupWindow() {
        guard let window = window else { return }
        
        // Window skeleton: 52pt titlebar (a .unified empty toolbar pulls it to
        // the standard height) + 232pt sidebar + content. No separator between
        // the titlebar and the content area.
        // Just "Settings", the way System Settings titles itself — the app's name
        // is already on the window and in the menu, so repeating it here is noise.
        window.title = L("Settings")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        if window.toolbar == nil {
            window.toolbar = NSToolbar(identifier: "NotchLyricsSettingsToolbar")
        }
        window.titlebarSeparatorStyle = .none
        // Must stay false, or dragging in Media → Layout preview stops working.
        //
        // With it true, AppKit drags the whole window whenever you press and move
        // in the content area, and that outranks SwiftUI's .onDrag. The window
        // follows the cursor, the cursor never shifts relative to the window, and
        // the drop therefore always lands on the starting slot:
        // `processDropString` sees from == to and the swap becomes a no-op.
        //
        // The cost is that dragging the window background no longer moves the
        // window. The titlebar still does, and it is visible here.
        window.isMovableByWindowBackground = false
        // SettingsView installs one system material plus a single scrim over
        // the content area, with the sidebar and group cards as translucent
        // layers on top. The transparent titlebar is outside that view, so the
        // window needs its own opaque colour — otherwise a strip of desktop
        // shows above a dark window.
        backgroundCancellable = Defaults.publisher(.notchBackground)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                guard change.newValue != change.oldValue else { return }
                self?.applySettingsWindowChrome(for: change.newValue)
            }

        // The settings window is always dark. The three backgrounds are
        // qualities of a dark surface (NLSettingsSurface's dark branch), so on
        // a light-mode system the window would otherwise resolve every
        // nlDynamic token to its light value and render as a plain white
        // window no matter which background the user picked. Forcing darkAqua
        // pins the palette to the dark branch and lets the chosen background
        // (deep / frosted / clear) tint it. -appearance-light stays as a
        // debug escape hatch for comparing both palettes.
        if ProcessInfo.processInfo.arguments.contains("-appearance-light") {
            window.appearance = NSAppearance(named: .aqua)
        } else {
            window.appearance = NSAppearance(named: .darkAqua)
        }
        
        // Make it behave like a regular app window with proper Spaces support
        // Omit `.fullScreenAuxiliary` — it can nudge WindowServer during appearance
        // tier updates while this window is open (hypothesis O).
        // `.managed` only: `participatesInCycle` can pull Mission Control across
        // desktops when the app briefly reactivates during sidebar navigation.
        window.collectionBehavior = [.managed]
        
        // Ensure proper window behavior
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = false
        
        // Configure window to be a standard document-style window
        window.isRestorable = false
        window.identifier = NSUserInterfaceItemIdentifier("NotchLyricsSettingsWindow")
        
        // Create the SwiftUI content
        let settingsView = SettingsView(updaterController: updaterController)
        let hostingView = SettingsHostingView(rootView: settingsView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hostingView
        applySettingsWindowChrome(for: Defaults[.notchBackground])

        // Handle window closing
        window.delegate = self
    }

    /// Titlebar stays an opaque colour. The content view stays clear so the
    /// system material in `NLSettingsBackdrop` can show through.
    private func applySettingsWindowChrome(for style: NLBackground) {
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = NLSettingsSurface.titlebarNSColor(style)
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
    }

    /// Clicking anywhere outside the settings window — the desktop, another
    /// app's window — should put it away, the same muscle memory as the notch
    /// itself. A *global* event monitor is the right tool: it only ever sees
    /// events delivered to other applications, so clicks inside this window
    /// (pickers, menus, text fields) and the activation dance of showWindow
    /// itself can never trip it. Cmd-Tab intentionally does not dismiss.
    private func setOutsideClickDismissal(_ active: Bool) {
        if active {
            guard outsideClickMonitor == nil else { return }
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.dismissIfVisible() }
            }
        } else {
            if let monitor = outsideClickMonitor {
                NSEvent.removeMonitor(monitor)
            }
            outsideClickMonitor = nil
        }
    }

    private func dismissIfVisible() {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        close()
    }
    
    func showWindow() {
        NotchViewCoordinator.shared.isSettingsWindowOpen = true
        // Stay `.accessory`: switching to `.regular` makes WindowServer gather app
        // windows across Mission Control desktops and can jump Spaces.
        if window?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            window?.orderFrontRegardless()
            window?.makeKeyAndOrderFront(nil)
            return
        }

        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        window?.center()

        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in
            self?.window?.makeKeyAndOrderFront(nil)
            self?.setOutsideClickDismissal(true)
        }
    }

    override func close() {
        setOutsideClickDismissal(false)
        super.close()
        relinquishFocus()
    }
    
    private func relinquishFocus() {
        NotchViewCoordinator.shared.isSettingsWindowOpen = false
        window?.orderOut(nil)
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        relinquishFocus()
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }
    
    func windowDidBecomeKey(_ notification: Notification) {
        NotchViewCoordinator.shared.isSettingsWindowOpen = true
    }

    func windowDidResignKey(_ notification: Notification) {
        if window?.isVisible != true {
            NotchViewCoordinator.shared.isSettingsWindowOpen = false
        }
    }
    
}

/// The settings backdrop draws through the transparent titlebar, so clicks on
/// that strip land here instead of on AppKit's drag region. Drag that band;
/// leave the rest of the content, including media-slot drags, alone.
private final class SettingsHostingView: NSHostingView<SettingsView> {
    override func mouseDown(with event: NSEvent) {
        guard let window, isInTitlebar(event, window: window), !isOnWindowButton(event, window: window) else {
            super.mouseDown(with: event)
            return
        }
        window.performDrag(with: event)
    }

    private func isInTitlebar(_ event: NSEvent, window: NSWindow) -> Bool {
        let y = event.locationInWindow.y
        let band = window.frame.height - window.contentLayoutRect.height
        if band > 1 {
            return y >= window.contentLayoutRect.maxY
        }
        let height = window.contentView?.bounds.height ?? window.frame.height
        return y >= height - 52
    }

    private func isOnWindowButton(_ event: NSEvent, window: NSWindow) -> Bool {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return kinds.contains { kind in
            guard let button = window.standardWindowButton(kind) else { return false }
            let point = button.convert(event.locationInWindow, from: nil)
            return button.bounds.contains(point)
        }
    }
}
