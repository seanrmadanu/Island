import AwarenessCore
import Foundation

enum ConfigStore {
    /// Tests point this (and `Log.url`) at a temporary folder.
    static var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Awareness", isDirectory: true)
    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    /// Loads the config, writing the defaults first if there is no file yet.
    static func load() -> AwarenessConfig {
        if let data = try? Data(contentsOf: fileURL) {
            do {
                var config = try JSONDecoder().decode(AwarenessConfig.self, from: data)
                // Once: the old default (3 s, shared by all words) becomes the new default (2 s, per word).
                if !UserDefaults.standard.bool(forKey: "awareness.cooldownPerWord") {
                    UserDefaults.standard.set(true, forKey: "awareness.cooldownPerWord")
                    if config.cooldownSeconds == 3 { config.cooldownSeconds = 2; save(config) }
                }
                return config
            } catch {
                Log.write("config.json could not be read (\(error.localizedDescription)); using defaults")
                return AwarenessConfig()
            }
        }
        let config = AwarenessConfig()
        save(config)
        return config
    }

    static func save(_ config: AwarenessConfig) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: fileURL, options: .atomic)
        } catch {
            Log.write("Could not save config: \(error.localizedDescription)")
        }
    }
}

enum Log {
    static var url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Awareness.log")
    private static let queue = DispatchQueue(label: "awareness.log")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Prints and appends to ~/Library/Logs/Awareness.log. Only events are logged, never audio or transcripts beyond the trigger.
    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        print(line)
        queue.async {
            let data = Data((line + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? data.write(to: url)
            }
        }
    }
}
