//
//  NotchViewCoordinator.swift
//  Notch Lyrics
//
//  Created by Alexander on 2024-11-20.
//

import AppKit
import Combine
import Defaults
import SwiftUI

enum SneakContentType {
    case brightness
    case volume
    case backlight
    case music
    case mic
    case battery
    case download
}

struct sneakPeek {
    var show: Bool = false
    var type: SneakContentType = .music
    var value: CGFloat = 0
    var icon: String = ""
}

struct SharedSneakPeek: Codable {
    var show: Bool
    var type: String
    var value: String
    var icon: String
}

enum BrowserType {
    case chromium
    case safari
}

struct ExpandedItem {
    var show: Bool = false
    var type: SneakContentType = .battery
    var value: CGFloat = 0
    var browser: BrowserType = .chromium
}

@MainActor
class NotchViewCoordinator: ObservableObject {
    static let shared = NotchViewCoordinator()

    /// The tab on screen. Seeded from the saved home page so the first expand
    /// after launch lands where the user chose, not always on `.home`.
    @Published var currentView: NotchViews = NotchViewCoordinator.initialView()

    /// Whether the quick-note editor may take the keyboard.
    ///
    /// The notch window is a non-activating panel — it must never steal focus on
    /// its own, which is why `canBecomeKey` is driven by this flag instead of
    /// being unconditionally true. It goes up only while the quick-note tab is
    /// on screen, and back down the moment that tab is left.
    @Published var quickNoteWantsFocus: Bool = false

    /// Whether a file drag is currently hovering over the notch.
    ///
    /// The notch window is a non-activating panel whose `canBecomeKey`/`canBecomeMain`
    /// are otherwise `false` so it never steals focus from the app you're using.
    /// But a cross-app drag (e.g. a file dragged out of Finder) can only be
    /// *delivered* to the window if it is allowed to become key at drop time —
    /// otherwise AppKit bounces the drag back. This flag goes up the moment any
    /// drop zone is targeted and lets the window accept the drop, then back down
    /// on drag exit. It does not affect click focus: outside a drag,
    /// `canBecomeKey` still returns `false`.
    @Published var isDragTargeting: Bool = false

    /// Set by the window's drop handler right after a file drop is accepted, so
    /// the SwiftUI side can reveal the shelf. State is mutated *after* the drop
    /// on purpose: touching the window or the view tree while a drag is in
    /// flight cancels the session and the file never lands.
    @Published var pendingShelfReveal: Bool = false

    /// Set for one beat right after a file drop is accepted, so the auto-close
    /// (triggered when `isDragTargeting` falls back to false) is suppressed and
    /// the freshly staged file stays on screen instead of vanishing instantly.
    var didDropFile: Bool = false

    /// Frame of the left-hand "send / AirDrop" square, in **window base
    /// coordinates** (origin bottom-left), reported by `FileShareView`.
    ///
    /// The window itself is the drag destination (see `NotchSkyLightWindow`),
    /// which means every drop anywhere in the notch would otherwise be staged.
    /// Comparing `NSDraggingInfo.draggingLocation` against this rect is what
    /// lets a drop on the share square trigger the share sheet instead.
    ///
    /// Deliberately NOT `@Published`: it is written from `NSView` layout
    /// callbacks, and republishing there would re-enter the SwiftUI layout pass
    /// mid-drag — the exact thing that kills a drag session.
    var airDropZoneRect: CGRect = .zero

    /// The AppKit view behind the share square, kept only so the window's drag
    /// callbacks can light up its border. Highlighting through Core Animation
    /// avoids touching SwiftUI state while a drag is in flight.
    weak var airDropZoneView: ZoneFrameView?

    /// Whether the quick-note editor currently holds the keyboard.
    ///
    /// Distinct from `quickNoteWantsFocus`, which is raised merely by sitting on
    /// the tab. This one means the caret is live and the user is typing, which
    /// is the moment the notch must not auto-close: the pointer is usually
    /// parked away from the notch by then, so a hover-out would collapse the
    /// panel and take the sentence with it.
    @Published var quickNoteIsEditing: Bool = false

    @Published var helloAnimationRunning: Bool = false
    /// While the settings window is open, the expanded notch skips system
    /// glass so two behind-window materials do not flash a private Space.
    /// The closed strip stays on screen and still accepts hover and swipe.
    @Published var isSettingsWindowOpen: Bool = false
    private var sneakPeekDispatch: DispatchWorkItem?
    private var expandingViewDispatch: DispatchWorkItem?
    private var hudEnableTask: Task<Void, Never>?

    @AppStorage("firstLaunch") var firstLaunch: Bool = true
    @AppStorage("showWhatsNew") var showWhatsNew: Bool = true
    @AppStorage("musicLiveActivityEnabled") var musicLiveActivityEnabled: Bool = true
    @AppStorage("currentMicStatus") var currentMicStatus: Bool = true

    @AppStorage("alwaysShowTabs") var alwaysShowTabs: Bool = true {
        didSet {
            if !alwaysShowTabs {
                openLastTabByDefault = false
                currentView = defaultHomeView
            }
        }
    }

    @AppStorage("openLastTabByDefault") var openLastTabByDefault: Bool = false {
        didSet {
            if openLastTabByDefault {
                alwaysShowTabs = true
            }
        }
    }

    /// Which tab the notch opens to when `openLastTabByDefault` is off. Stored
    /// in `UserDefaults` directly rather than `@AppStorage` so the settings
    /// picker and the close path read and write the same `@Published` value.
    @Published var defaultHomeView: NotchViews = NotchViewCoordinator.initialView() {
        didSet {
            UserDefaults.standard.set(defaultHomeView.rawValue, forKey: "defaultHomeView")
        }
    }

    // MARK: - Visible panels

    /// Panels left after the switches in Settings › Appearance › Tabs.
    var visiblePanels: [NotchViews] {
        NotchViews.allCases.filter { !Defaults[.hiddenTabs].contains($0.rawValue) }
    }

    func isPanelVisible(_ view: NotchViews) -> Bool {
        !Defaults[.hiddenTabs].contains(view.rawValue)
    }

    /// Where the notch lands when nothing else decides: the chosen home page,
    /// unless that panel is switched off — then the first panel that is left.
    var resolvedHomeView: NotchViews {
        isPanelVisible(defaultHomeView) ? defaultHomeView : (visiblePanels.first ?? .home)
    }

    /// Repairs the selection after the visible set changes, so a panel that was
    /// just switched off cannot stay on screen behind a tab bar that no longer
    /// lists it.
    func clampToVisiblePanels() {
        guard !isPanelVisible(currentView) else { return }
        currentView = resolvedHomeView
    }

    /// Launch value for both `currentView` and `defaultHomeView`.
    ///
    /// The stored home page is honoured only while its panel is visible;
    /// otherwise the first visible one wins, so a disabled panel can never be
    /// the thing the notch opens to.
    private static func initialView() -> NotchViews {
        let stored = NotchViews(
            rawValue: UserDefaults.standard.string(forKey: "defaultHomeView") ?? "")
        let hidden = Defaults[.hiddenTabs]
        let visible = NotchViews.allCases.filter { !hidden.contains($0.rawValue) }
        if let stored, visible.contains(stored) { return stored }
        return visible.first ?? .home
    }
    
    @Default(.hudReplacement) var hudReplacement: Bool
    
    // Legacy storage for migration
    @AppStorage("preferred_screen_name") private var legacyPreferredScreenName: String?
    
    // New UUID-based storage
    @AppStorage("preferred_screen_uuid") var preferredScreenUUID: String? {
        didSet {
            if let uuid = preferredScreenUUID {
                selectedScreenUUID = uuid
            }
            NotificationCenter.default.post(name: Notification.Name.selectedScreenChanged, object: nil)
        }
    }

    @Published var selectedScreenUUID: String = NSScreen.main?.displayUUID ?? ""

    private var accessibilityObserver: Any?
    private var hudReplacementCancellable: AnyCancellable?

    private init() {
        // Perform migration from name-based to UUID-based storage
        if preferredScreenUUID == nil, let legacyName = legacyPreferredScreenName {
            // Try to find screen by name and migrate to UUID
            if let screen = NSScreen.screens.first(where: { $0.localizedName == legacyName }),
               let uuid = screen.displayUUID {
                preferredScreenUUID = uuid
                NSLog("✅ Migrated display preference from name '\(legacyName)' to UUID '\(uuid)'")
            } else {
                // Fallback to main screen if legacy screen not found
                preferredScreenUUID = NSScreen.main?.displayUUID
                NSLog("⚠️ Could not find display named '\(legacyName)', falling back to main screen")
            }
            // Clear legacy value after migration
            legacyPreferredScreenName = nil
        } else if preferredScreenUUID == nil {
            // No legacy value, use main screen
            preferredScreenUUID = NSScreen.main?.displayUUID
        }
        
        selectedScreenUUID = preferredScreenUUID ?? NSScreen.main?.displayUUID ?? ""
        // Observe changes to accessibility authorization and react accordingly
        accessibilityObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.accessibilityAuthorizationChanged,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                if Defaults[.hudReplacement] {
                    await MediaKeyInterceptor.shared.start(promptIfNeeded: false)
                }
            }
        }

        // Observe changes to hudReplacement
        hudReplacementCancellable = Defaults.publisher(.hudReplacement)
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self = self else { return }

                    self.hudEnableTask?.cancel()
                    self.hudEnableTask = nil

                    if change.newValue {
                        self.hudEnableTask = Task { @MainActor in
                            let granted = await XPCHelperClient.shared.ensureAccessibilityAuthorization(promptIfNeeded: true)
                            if Task.isCancelled { return }

                            if granted {
                                await MediaKeyInterceptor.shared.start()
                            } else {
                                Defaults[.hudReplacement] = false
                            }
                        }
                    } else {
                        MediaKeyInterceptor.shared.stop()
                    }
                }
            }

        Task { @MainActor in
            helloAnimationRunning = firstLaunch

            if Defaults[.hudReplacement] {
                let authorized = await XPCHelperClient.shared.isAccessibilityAuthorized()
                if !authorized {
                    Defaults[.hudReplacement] = false
                } else {
                    await MediaKeyInterceptor.shared.start(promptIfNeeded: false)
                }
            }
        }
    }
    
    @objc func sneakPeekEvent(_ notification: Notification) {
        let decoder = JSONDecoder()
        if let decodedData = try? decoder.decode(
            SharedSneakPeek.self, from: notification.userInfo?.first?.value as! Data)
        {
            let contentType =
                decodedData.type == "brightness"
                ? SneakContentType.brightness
                : decodedData.type == "volume"
                    ? SneakContentType.volume
                    : decodedData.type == "backlight"
                        ? SneakContentType.backlight
                        : decodedData.type == "mic"
                            ? SneakContentType.mic : SneakContentType.brightness

            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.numberStyle = .decimal
            let value = CGFloat((formatter.number(from: decodedData.value) ?? 0.0).floatValue)
            let icon = decodedData.icon

            print("Decoded: \(decodedData), Parsed value: \(value)")

            toggleSneakPeek(status: decodedData.show, type: contentType, value: value, icon: icon)

        } else {
            print("Failed to decode JSON data")
        }
    }

    func toggleSneakPeek(
        status: Bool, type: SneakContentType, duration: TimeInterval = 1.5, value: CGFloat = 0,
        icon: String = ""
    ) {
        sneakPeekDuration = duration
        if type != .music {
            // close()
            if !Defaults[.hudReplacement] {
                return
            }
        }
        Task { @MainActor in
            withAnimation(.smooth) {
                self.sneakPeek.show = status
                self.sneakPeek.type = type
                self.sneakPeek.value = value
                self.sneakPeek.icon = icon
            }
        }

        if type == .mic {
            currentMicStatus = value == 1
        }
    }

    private var sneakPeekDuration: TimeInterval = 1.5
    private var sneakPeekTask: Task<Void, Never>?

    // Helper function to manage sneakPeek timer using Swift Concurrency
    private func scheduleSneakPeekHide(after duration: TimeInterval) {
        sneakPeekTask?.cancel()

        sneakPeekTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self = self, !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation {
                    self.toggleSneakPeek(status: false, type: .music)
                    self.sneakPeekDuration = 1.5
                }
            }
        }
    }

    @Published var sneakPeek: sneakPeek = .init() {
        didSet {
            if sneakPeek.show {
                scheduleSneakPeekHide(after: sneakPeekDuration)
            } else {
                sneakPeekTask?.cancel()
            }
        }
    }

    func toggleExpandingView(
        status: Bool,
        type: SneakContentType,
        value: CGFloat = 0,
        browser: BrowserType = .chromium
    ) {
        Task { @MainActor in
            withAnimation(.smooth) {
                self.expandingView.show = status
                self.expandingView.type = type
                self.expandingView.value = value
                self.expandingView.browser = browser
            }
        }
    }

    private var expandingViewTask: Task<Void, Never>?

    @Published var expandingView: ExpandedItem = .init() {
        didSet {
            if expandingView.show {
                expandingViewTask?.cancel()
                let duration: TimeInterval = (expandingView.type == .download ? 2 : 3)
                let currentType = expandingView.type
                expandingViewTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(duration))
                    guard let self = self, !Task.isCancelled else { return }
                    self.toggleExpandingView(status: false, type: currentType)
                }
            } else {
                expandingViewTask?.cancel()
            }
        }
    }
    
    func showEmpty() {
        currentView = resolvedHomeView
    }
}
