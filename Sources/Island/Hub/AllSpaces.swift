import AppKit

/// Keeps the island on screen while you swipe between desktops and full-screen apps.
///
/// A window that joins every Space (`.canJoinAllSpaces`) is still taken off screen and put back while macOS slides
/// from one Space to the next, so the island blinked out on every swipe. Windows in a Space of their own, shown above
/// all the others, aren't part of that slide: they stay put. macOS has no public API for this; these are the
/// window server's own calls (the same ones other notch apps use). If they ever stop working, the island simply
/// behaves as before.
@MainActor
final class AllSpaces {
    private let space: UInt64
    private var windowNumbers: [Int] = []

    /// `level`: where the space sits among the others. The highest, so nothing slides over it.
    init(level: Int = Int(Int32.max)) {
        let cid = _CGSDefaultConnection()
        // 1: a plain space. Other values make Finder draw desktop icons in it.
        space = CGSSpaceCreate(cid, 1, nil)
        CGSSpaceSetAbsoluteLevel(cid, space, level)
        CGSShowSpaces(cid, [NSNumber(value: space)] as NSArray)
    }

    /// Puts `window` in this space (and takes out whatever was there before).
    func hold(_ window: NSWindow) {
        let cid = _CGSDefaultConnection()
        let spaces = [NSNumber(value: space)] as NSArray
        if !windowNumbers.isEmpty {
            CGSRemoveWindowsFromSpaces(cid, windowNumbers.map { NSNumber(value: $0) } as NSArray, spaces)
        }
        windowNumbers = [window.windowNumber]
        CGSAddWindowsToSpaces(cid, windowNumbers.map { NSNumber(value: $0) } as NSArray, spaces)
    }

    deinit {
        let cid = _CGSDefaultConnection()
        CGSHideSpaces(cid, [NSNumber(value: space)] as NSArray)
        CGSSpaceDestroy(cid, space)
    }
}

// The window server's Space calls (private; stable across macOS releases for many years).
@_silgen_name("_CGSDefaultConnection")
private func _CGSDefaultConnection() -> UInt
@_silgen_name("CGSSpaceCreate")
private func CGSSpaceCreate(_ cid: UInt, _ flag: Int, _ options: NSDictionary?) -> UInt64
@_silgen_name("CGSSpaceDestroy")
private func CGSSpaceDestroy(_ cid: UInt, _ space: UInt64)
@_silgen_name("CGSSpaceSetAbsoluteLevel")
private func CGSSpaceSetAbsoluteLevel(_ cid: UInt, _ space: UInt64, _ level: Int)
@_silgen_name("CGSAddWindowsToSpaces")
private func CGSAddWindowsToSpaces(_ cid: UInt, _ windows: NSArray, _ spaces: NSArray)
@_silgen_name("CGSRemoveWindowsFromSpaces")
private func CGSRemoveWindowsFromSpaces(_ cid: UInt, _ windows: NSArray, _ spaces: NSArray)
@_silgen_name("CGSHideSpaces")
private func CGSHideSpaces(_ cid: UInt, _ spaces: NSArray)
@_silgen_name("CGSShowSpaces")
private func CGSShowSpaces(_ cid: UInt, _ spaces: NSArray)
