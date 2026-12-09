import CryptoKit
import Foundation

/// A custom tool: a folder in ~/Library/Application Support/Island/Tools holding `tool.json` and a program.
/// The format is written up for people (and their AIs) in docs/TOOLS.md.
struct ToolManifest: Codable, Equatable {
    var name: String
    var symbol: String?
    var description: String?
    /// The program to run, relative to the tool's folder ("main.py", "./run.sh").
    var run: String
    var settings: [Setting]?
    var buttons: [ButtonSpec]?

    struct Setting: Codable, Equatable {
        enum Kind: String, Codable { case toggle, choice, text }
        var key: String
        var label: String
        var type: Kind
        var options: [String]?
        var `default`: SettingValue?
    }

    struct ButtonSpec: Codable, Equatable {
        var id: String
        var label: String
    }

    enum Problem: LocalizedError, Equatable {
        case missingManifest, badManifest(String), badRun(String)
        var errorDescription: String? {
            switch self {
            case .missingManifest: "No tool.json in the folder"
            case .badManifest(let why): "tool.json isn\u{2019}t valid: \(why)"
            case .badRun(let why): "Can\u{2019}t run it: \(why)"
            }
        }
    }

    static func load(folder: URL) throws -> ToolManifest {
        let url = folder.appendingPathComponent("tool.json")
        guard let data = try? Data(contentsOf: url) else { throw Problem.missingManifest }
        let m: ToolManifest
        do { m = try JSONDecoder().decode(ToolManifest.self, from: data) } catch {
            throw Problem.badManifest(Self.describe(error))
        }
        guard !m.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Problem.badManifest("\"name\" is empty") }
        _ = try m.program(in: folder)
        return m
    }

    /// The program and the arguments to start it with. The program must be inside the tool's folder.
    func program(in folder: URL) throws -> (executable: URL, arguments: [String]) {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath()
        let file = base.appendingPathComponent(run).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(base.path + "/") else { throw Problem.badRun("\"run\" must be a file inside the tool\u{2019}s folder") }
        guard FileManager.default.fileExists(atPath: file.path) else { throw Problem.badRun("\(run) doesn\u{2019}t exist") }
        switch file.pathExtension.lowercased() {
        case "sh", "bash", "zsh": return (URL(fileURLWithPath: "/bin/" + (file.pathExtension == "zsh" ? "zsh" : "bash")), [file.path])
        case "py": return (URL(fileURLWithPath: "/usr/bin/env"), ["python3", file.path])
        case "js", "mjs": return (URL(fileURLWithPath: "/usr/bin/env"), ["node", file.path])
        case "rb": return (URL(fileURLWithPath: "/usr/bin/env"), ["ruby", file.path])
        case "swift": return (URL(fileURLWithPath: "/usr/bin/env"), ["swift", file.path])
        default:
            guard FileManager.default.isExecutableFile(atPath: file.path) else {
                throw Problem.badRun("\(run) isn\u{2019}t executable (chmod +x it, or use .sh, .py, .js, .rb or .swift)")
            }
            return (file, [])
        }
    }

    /// A hash of every file in the folder. Allowing a tool allows exactly these files; any change asks again.
    static func fingerprint(folder: URL) -> String {
        var hasher = SHA256()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true }
            .map { $0.standardizedFileURL }
            .sorted { $0.path < $1.path }
        for file in files.prefix(500) {
            hasher.update(data: Data(file.path.dropFirst(folder.standardizedFileURL.path.count).utf8))
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
               let data = try? Data(contentsOf: file) {
                hasher.update(data: data)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): return "\"\(key.stringValue)\" is missing"
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c):
            return "\"\(c.codingPath.map(\.stringValue).joined(separator: "."))\" has the wrong type"
        case DecodingError.dataCorrupted(let c): return c.debugDescription
        default: return error.localizedDescription
        }
    }
}

/// A setting's value: on/off or text.
enum SettingValue: Codable, Equatable, Hashable {
    case bool(Bool), string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .string(n == n.rounded() ? String(Int(n)) : String(n)) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let b): try c.encode(b)
        case .string(let s): try c.encode(s)
        }
    }
}

/// What a tool says, one JSON object per line on its standard output.
enum ToolMessage: Equatable {
    case status(String)
    case activity(title: String, detail: String, live: Bool)
    case clearActivity
    case alert(title: String, subtitle: String, symbol: String?, seconds: Double)
    case notify(String)
    case log(String)

    /// Longest line read; longer ones are dropped.
    static let maxLine = 16_384

    static func parse(_ line: String) -> [ToolMessage]? {
        guard line.utf8.count <= maxLine, let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out: [ToolMessage] = []
        func text(_ v: Any?, _ limit: Int) -> String? { (v as? String).map { String($0.prefix(limit)) } }
        if let s = text(object["status"], 60) { out.append(.status(s)) }
        if object.keys.contains("activity") {
            if let a = object["activity"] as? [String: Any], let title = text(a["title"], 60) {
                out.append(.activity(title: title, detail: text(a["detail"], 120) ?? "", live: a["live"] as? Bool ?? false))
            } else {
                out.append(.clearActivity)
            }
        }
        if let a = object["alert"] as? [String: Any], let title = text(a["title"], 60) {
            let seconds = (a["seconds"] as? Double).map { min(15, max(2, $0)) } ?? 5
            out.append(.alert(title: title, subtitle: text(a["subtitle"], 120) ?? "", symbol: text(a["symbol"], 60),
                              seconds: seconds))
        }
        if let n = text(object["notify"], 200) { out.append(.notify(n)) }
        if let l = text(object["log"], 500) { out.append(.log(l)) }
        return out.isEmpty ? nil : out
    }
}
