import AVFoundation
import SoundAnalysis

/// Listens for knocking and doorbells with macOS's built-in sound classifier (the same one
/// behind Sound Recognition in Accessibility settings). Runs on this Mac, nothing is uploaded.
///
/// To avoid alerts from typing or tapping the desk, a knock needs either one very confident
/// window, or two windows in a row above the threshold (real knocks are a few raps long).
final class KnockDetector: NSObject, SNResultsObserving {
    var onKnock: (@Sendable (_ label: String, _ confidence: Double) -> Void)?
    private let analyzer: SNAudioStreamAnalyzer
    private let queue = DispatchQueue(label: "awareness.knock", qos: .utility)
    private let threshold: Double
    private var labels: [String] = []
    private var lastAbove: (time: Double, label: String)?
    private var lastFired = -10.0

    init(sampleRate: Double, threshold: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw NSError(domain: "KnockDetector", code: 1)
        }
        analyzer = SNAudioStreamAnalyzer(format: format)
        self.threshold = threshold
        super.init()
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.overlapFactor = 0.5
        // Knocking and doorbell labels this macOS version knows.
        labels = request.knownClassifications.filter { id in
            let l = id.lowercased()
            if l.contains("engine") { return false } // "engine_knocking" is a car sound
            return l.contains("knock") || l.contains("doorbell") || l.contains("door_bell") || l == "ding_dong"
        }
        try analyzer.add(request, withObserver: self)
    }

    var knownLabels: [String] { labels }

    /// Called from the audio thread with the same mono buffers speech recognition gets.
    func append(_ buffer: AVAudioPCMBuffer, startFrame: Int64) {
        queue.async { self.analyzer.analyze(buffer, atAudioFramePosition: AVAudioFramePosition(startFrame)) }
    }

    func stop() {
        queue.async { self.analyzer.removeAllRequests() }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let time = result.timeRange.start.seconds
        var best: (String, Double)?
        for label in labels {
            if let c = result.classification(forIdentifier: label), c.confidence >= threshold,
               c.confidence > (best?.1 ?? 0) {
                best = (label, c.confidence)
            }
        }
        guard let (label, confidence) = best else { return }
        let confirmed = confidence >= 0.9 || (lastAbove.map { time - $0.time <= 1.5 } ?? false)
        lastAbove = (time, label)
        guard confirmed, time - lastFired > 3 else { return }
        lastFired = time
        onKnock?(label, confidence)
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        Log.write("Knock detection stopped: \(error.localizedDescription)")
    }
}
