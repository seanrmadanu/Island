import Foundation
import Speech

/// Downloads the on-device speech model SpeechAnalyzer needs (`Island --install-speech-model`).
enum SpeechModelInstall {
    static func run(localeID: String) async -> Int32 {
        guard #available(macOS 26, *) else { print("Needs macOS 26"); return 1 }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else {
            print("SpeechTranscriber isn't available for \(localeID)"); return 1
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])
        let before = await AssetInventory.status(forModules: [transcriber])
        print("Model for \(locale.identifier): \(before)")
        if before == .installed { return 0 }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                print("Downloading…")
                try await request.downloadAndInstall()
            }
        } catch {
            print("Download failed: \(error.localizedDescription)"); return 1
        }
        let after = await AssetInventory.status(forModules: [transcriber])
        print("Model for \(locale.identifier): \(after)")
        return after == .installed ? 0 : 1
    }
}
