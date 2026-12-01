//
//  NLSpaceJanitor.swift
//  Notch Lyrics
//
//  On launch, hide/destroy only private spaces this app registered (CGS/SLS).
//  Never touch alien orphan desktops on tier changes — that caused Mission Control flash.
//

import Foundation

enum NLSpaceJanitor {
    private static let cgsIDsKey = "nl.persistedCGSSpaceIDs"
    private static let slsIDsKey = "nl.persistedSLSSpaceIDs"

    static func registerCGSSpaceID(_ id: UInt64) {
        var list = UserDefaults.standard.array(forKey: cgsIDsKey) as? [UInt64] ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(list, forKey: cgsIDsKey)
    }

    static func registerSLSSpaceID(_ id: Int32) {
        var list = UserDefaults.standard.array(forKey: slsIDsKey) as? [Int] ?? []
        let n = Int(id)
        guard !list.contains(n) else { return }
        list.append(n)
        UserDefaults.standard.set(list, forKey: slsIDsKey)
    }

    static func cleanupOnLaunch() {
        let conn = _CGSDefaultConnection()
        for raw in UserDefaults.standard.array(forKey: cgsIDsKey) as? [UInt64] ?? [] {
            CGSHideSpaces(conn, [NSNumber(value: raw)] as NSArray)
            CGSSpaceDestroy(conn, raw)
        }
        if let slsConn = slsMainConnection(), let hide = slsHideSpaces() {
            for raw in UserDefaults.standard.array(forKey: slsIDsKey) as? [Int] ?? [] {
                _ = hide(slsConn, [raw] as CFArray)
            }
        }
    }

    private static func slsMainConnection() -> Int32? {
        let handler = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_NOW
        )
        guard handler != nil else { return nil }
        typealias F_Main = @convention(c) () -> Int32
        guard let sym = dlsym(handler, "SLSMainConnectionID") else { return nil }
        return unsafeBitCast(sym, to: F_Main.self)()
    }

    private static func slsHideSpaces() -> ((Int32, CFArray) -> Int32)? {
        let handler = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_NOW
        )
        guard handler != nil else { return nil }
        typealias F_Hide = @convention(c) (Int32, CFArray) -> Int32
        guard let sym = dlsym(handler, "SLSHideSpaces") else { return nil }
        return unsafeBitCast(sym, to: F_Hide.self)
    }
}