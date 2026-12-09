import Foundation

/// syncType's pure rules: the hotkey chord, which accessibility roles count as a text field, and what text
/// each picked field should hold. No AppKit, so `swift test --filter SyncTypeCoreTests` can check them.

/// Spots "hold right ⌘ + right ⇧, then double-tap left ⌘". Feed it every modifier change (flagsChanged).
public struct ChordDetector {
    // Device-dependent modifier bits (IOKit's NX_DEVICE…KEYMASK): these tell left and right keys apart.
    public static let leftCommand: UInt = 0x08
    public static let rightCommand: UInt = 0x10
    public static let rightShift: UInt = 0x04
    public static let leftCommandKeyCode: UInt16 = 55

    /// How close together the two left-⌘ taps must be.
    public let window: TimeInterval
    private var lastTap: TimeInterval?
    private var leftDown = false

    public init(window: TimeInterval = 0.45) { self.window = window }

    /// `flags` is the event's raw modifier flags, `keyCode` the key that changed. Returns true when the chord completes.
    public mutating func handle(flags: UInt, keyCode: UInt16, time: TimeInterval) -> Bool {
        let holding = flags & Self.rightCommand != 0 && flags & Self.rightShift != 0
        let leftNow = flags & Self.leftCommand != 0
        defer { leftDown = leftNow }
        guard holding else { lastTap = nil; return false }
        // A tap counts when left ⌘ goes down.
        guard keyCode == Self.leftCommandKeyCode, leftNow, !leftDown else { return false }
        if let last = lastTap, time - last <= window {
            lastTap = nil
            return true
        }
        lastTap = time
        return false
    }
}

public enum FieldRules {
    /// Roles syncType can type into. Password fields (AXSecureTextField) are never picked.
    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    public static func isTypable(role: String?, subrole: String?) -> Bool {
        guard let role else { return false }
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return false }
        return textRoles.contains(role)
    }
}

/// One picked field: the text it had when picked. Whatever you type is added after it.
public struct SyncedField: Equatable {
    public let original: String

    public init(original: String) { self.original = original }

    public func text(typed: String) -> String { original + typed }
}

/// The list of picked fields, numbered in the order they were clicked. Clicking a picked field again drops it.
public struct FieldSelection<Key: Equatable> {
    public private(set) var keys: [Key] = []

    public init() {}

    /// Adds the field, or removes it if it was already picked. Returns true if it's now picked.
    @discardableResult
    public mutating func toggle(_ key: Key) -> Bool {
        if let index = keys.firstIndex(of: key) {
            keys.remove(at: index)
            return false
        }
        keys.append(key)
        return true
    }

    /// The badge number for a field (1-based), or nil if it isn't picked.
    public func number(of key: Key) -> Int? { keys.firstIndex(of: key).map { $0 + 1 } }

    public var count: Int { keys.count }
}

public enum SyncTypeShortcuts {
    /// ⌘U while syncType is open: pick files to add to every picked field. Only ⌘ (⇧, ⌥ or ⌃ with it don't count).
    public static func isAttachFiles(characters: String?, command: Bool, otherModifiers: Bool) -> Bool {
        command && !otherModifiers && characters?.lowercased() == "u"
    }
}
