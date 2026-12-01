//
//  NotchLockScreenSpace.swift
//  Notch Lyrics
//
//  Lock-screen overlay space without calling `SLSShowSpaces` (SkyLightWindow’s
//  `SkyLightOperator` registers a blank Mission Control desktop on init).
//

import AppKit

enum NotchLockScreenSpace {
    private static var connection: Int32?
    private static var space: Int32?

    /// Whether this process created a lock-screen space (diagnostics only).
    static var isProvisioned: Bool { space != nil }

    static func attach(_ window: NSWindow) {
        guard ensureSpace() else { return }
        guard let conn = connection, let sid = space,
              let add = bindings()?.addRemove
        else { return }

        _ = add(conn, sid, [window.windowNumber] as CFArray, 7)
        hideFromMissionControl()
    }

    static func detach(_ window: NSWindow) {
        guard let conn = connection, let sid = space,
              let remove = bindings()?.removeFromSpaces
        else { return }

        _ = remove(conn, [window.windowNumber] as CFArray, [sid] as CFArray)
        hideFromMissionControl()
    }

    static func hideFromMissionControl() {
        guard let conn = connection, let sid = space,
              let hide = bindings()?.hideSpaces
        else { return }
        _ = hide(conn, [sid] as CFArray)
    }

  @discardableResult
    private static func ensureSpace() -> Bool {
        if space != nil {
            hideFromMissionControl()
            return true
        }
        guard let b = bindings() else { return false }

        let conn = b.mainConnectionID()
        let sid = b.create(conn, 1, 0)
        _ = b.setLevel(conn, sid, 400) // notification center @ screen lock

        connection = conn
        space = sid
        NLSpaceJanitor.registerSLSSpaceID(sid)
        hideFromMissionControl()
        return true
    }

    private struct Bindings {
        let mainConnectionID: () -> Int32
        let create: (Int32, Int32, Int32) -> Int32
        let setLevel: (Int32, Int32, Int32) -> Int32
        let hideSpaces: (Int32, CFArray) -> Int32
        let addRemove: (Int32, Int32, CFArray, Int32) -> Int32
        let removeFromSpaces: (Int32, CFArray, CFArray) -> Int32
    }

    private static func bindings() -> Bindings? {
        let handler = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_NOW
        )
        guard handler != nil else { return nil }

        typealias F_Main = @convention(c) () -> Int32
        typealias F_Create = @convention(c) (Int32, Int32, Int32) -> Int32
        typealias F_SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
        typealias F_Hide = @convention(c) (Int32, CFArray) -> Int32
        typealias F_AddRemove = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
        typealias F_Remove = @convention(c) (Int32, CFArray, CFArray) -> Int32

        guard
            let main = unsafeBitCast(dlsym(handler, "SLSMainConnectionID"), to: F_Main?.self),
            let create = unsafeBitCast(dlsym(handler, "SLSSpaceCreate"), to: F_Create?.self),
            let setLevel = unsafeBitCast(dlsym(handler, "SLSSpaceSetAbsoluteLevel"), to: F_SetLevel?.self),
            let hide = unsafeBitCast(dlsym(handler, "SLSHideSpaces"), to: F_Hide?.self),
            let addRemove = unsafeBitCast(
                dlsym(handler, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
                to: F_AddRemove?.self
            ),
            let remove = unsafeBitCast(dlsym(handler, "SLSRemoveWindowsFromSpaces"), to: F_Remove?.self)
        else { return nil }

        return Bindings(
            mainConnectionID: main,
            create: create,
            setLevel: setLevel,
            hideSpaces: hide,
            addRemove: addRemove,
            removeFromSpaces: remove
        )
    }
}