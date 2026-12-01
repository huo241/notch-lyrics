//
//  NotchSpaceManager.swift
//  Notch Lyrics
//
//  Created by Alexander on 2024-10-27.
//

import AppKit

class NotchSpaceManager {
    static let shared = NotchSpaceManager()

    /// Created lazily when (and only when) a window is attached via `attach(_:)`.
    private(set) var notchSpace: CGSSpace?

    var debugNotchSpaceID: UInt64? { notchSpace?.debugSpaceIdentifier }

    private init() {}

    /// Attach a window to the max-level space (full-screen overlay). The notch
    /// stays on the user desktop by default so appearance changes do not flash
    /// a private Mission Control desktop.
    func attach(_ window: NSWindow) {
        let space = notchSpace ?? {
            let created = CGSSpace(level: 2147483647)
            created.hideFromMissionControl()
            notchSpace = created
            return created
        }()
        space.windows.insert(window)
    }

    func detach(_ window: NSWindow) {
        notchSpace?.windows.remove(window)
    }

    func hideFromMissionControl() {
        notchSpace?.hideFromMissionControl()
    }
}