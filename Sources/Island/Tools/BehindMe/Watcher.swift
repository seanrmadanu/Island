import AVFoundation
import AppKit
import CoreImage
import QuartzCore
import Vision
import os

enum Identity: Equatable {
    case unknown, owner, known(String)
}

/// One person, followed from frame to frame.
struct Person: Identifiable {
    let id: Int
    var rect: CGRect        // Vision's normalized box (0–1, origin bottom-left)
    var face: CGRect?       // face box, when the face was visible in the latest frame
    var distance: Double    // smoothed metres from the camera
    var speed = 0.0         // metres per second toward the camera
    var identity = Identity.unknown
    var atDesk = false      // the person sitting at the Mac, which is you
    var match = ""          // closest face match and its score, for the camera view

    fileprivate var lastSeen: CFTimeInterval
    fileprivate var frames = 1
    fileprivate var votes: [String?] = []
    fileprivate var lastCheck = 0
}

/// What one processed camera frame shows.
struct Frame {
    var people: [Person]    // confirmed people, nearest first
    var fps: Double
    var milliseconds: Double
}

/// Settings the video queue reads.
struct WatchOptions {
    var ignored: [CGRect] = []
    var testMode = false     // treat you like a stranger, to try it out
    var tolerance = 1.6      // how loosely faces are matched to known people
}

/// A request to save face photos of someone from the live camera.
struct FaceCapture {
    let name: String
    let owner: Bool
    let total = 20
    var saved = 0
    var started: CFTimeInterval?
    var lastSaved: CFTimeInterval = 0
    let progress: (_ saved: Int, _ total: Int, _ finished: Bool) -> Void   // called on main
}

enum WatcherError: LocalizedError {
    case noCamera
    var errorDescription: String? { "No camera found" }
}

/// Reads the webcam, finds people in the background, follows them between frames and works out who they are.
/// The camera faces you, so anything behind you is in its view.
final class Watcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Called on the main queue for every processed frame.
    var onFrame: ((Frame) -> Void)?

    let session = AVCaptureSession()
    let faces: FaceLibrary
    private(set) var cameraName = "No camera"
    private(set) var isRunning = false

    /// Approximate horizontal field of view of a MacBook camera at 16:9. Turns box size into distance.
    static let fieldOfView = 70.0
    /// Typical adult sizes, in metres.
    static let shoulderWidth = 0.38
    static let upperBodyWidth = 0.48
    static let faceWidth = 0.16
    /// The nearest person, if closer than this, is taken to be you at the desk.
    static let deskDistance = 1.1
    static let assumedUserDistance = 0.6

    private let queue = DispatchQueue(label: "behindme.video", qos: .userInteractive)
    private let ciContext = CIContext()
    private var configured = false
    private var camera: AVCaptureDevice?

    // Only touched on `queue`.
    private var options = WatchOptions()
    private var capture: FaceCapture?
    private var tracks: [Person] = []
    private var nextID = 1
    private var frameIndex = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var fps = 0.0
    private var slowest = 0.0
    private let log = Logger(subsystem: "com.seanmadanu.behindme", category: "speed")

    init(faces: FaceLibrary) {
        self.faces = faces
    }

    func setOptions(_ options: WatchOptions) { queue.async { self.options = options } }
    func startCapture(_ capture: FaceCapture) { queue.async { self.capture = capture } }

    /// True when macOS's Portrait video effect is on: it blurs the background, which hides people behind you.
    var portraitBlurOn: Bool { AVCaptureDevice.isPortraitEffectEnabled }

    /// When the last frame came in since the camera was started (main thread).
    private(set) var lastFrame: Date?

    /// Starts the camera, or starts it again if it stopped sending frames (another app took it, the Mac slept, or it
    /// was unplugged: then the camera itself is picked again).
    func start() throws {
        lastFrame = nil
        if configured, camera?.isConnected != true {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            session.commitConfiguration()
            configured = false
        }
        if !configured { try configure() }
        queue.async { [session] in
            // Stopping first matters: after an interruption the session can say it's running and send nothing.
            if session.isRunning { session.stopRunning() }
            session.startRunning()
        }
        isRunning = true
    }

    func stop() {
        queue.async { [self] in
            session.stopRunning()
            tracks = []
        }
        isRunning = false
        lastFrame = nil
    }

    private func configure() throws {
        // Built-in cameras only, so virtual cameras like OBS aren't picked.
        let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                       mediaType: .video, position: .unspecified).devices.first
        guard let device = builtIn ?? AVCaptureDevice.default(for: .video) else { throw WatcherError.noCamera }
        cameraName = device.localizedName
        camera = device

        // Center Stage crops and zooms on you, which would hide the room and throw off distances.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false

        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)

        session.beginConfiguration()
        // 16:9 keeps the full width of the sensor. Full HD keeps faces across the room big enough to recognize.
        for preset in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        // Ask for 30 fps, and don't drop below 24 in a dim room, so fast movement isn't missed.
        if (try? device.lockForConfiguration()) != nil {
            let ranges = device.activeFormat.videoSupportedFrameRateRanges
            if ranges.contains(where: { $0.maxFrameRate >= 30 }) {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            }
            if ranges.contains(where: { $0.minFrameRate <= 24 && $0.maxFrameRate >= 24 }) {
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 24)
            }
            device.unlockForConfiguration()
        }
        configured = true
    }

    // MARK: Per frame

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let start = CACurrentMediaTime()
        if lastFrameTime > 0 { fps = fps * 0.9 + 0.1 / max(0.001, start - lastFrameTime) }
        lastFrameTime = start
        frameIndex += 1

        // Every frame is processed. If one takes too long, the camera simply drops the next.
        let bodies = VNDetectHumanRectanglesRequest()   // upper-body boxes: still works when people are half out of frame
        let faceRequest = VNDetectFaceRectanglesRequest()
        let poses = VNDetectHumanBodyPoseRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([bodies, faceRequest, poses])

        let width = Double(CVPixelBufferGetWidth(pixels))
        let height = Double(CVPixelBufferGetHeight(pixels))
        let found = detections(bodies: bodies.results ?? [], faces: faceRequest.results ?? [],
                               poses: poses.results ?? [], width: width, height: height)
        follow(found, now: start)

        let image = CIImage(cvPixelBuffer: pixels)
        identify(in: image)
        saveCapture(from: image, now: start)

        // Three frames in a row (about a tenth of a second) before anyone counts, so one glitchy frame can't set off an alert.
        let confirmed = tracks.filter { $0.frames >= 3 }.sorted { $0.distance < $1.distance }
        let frame = Frame(people: confirmed, fps: fps, milliseconds: (CACurrentMediaTime() - start) * 1000)
        slowest = max(slowest, frame.milliseconds)
        if frameIndex % 150 == 0 {
            log.info("\(Int(self.fps)) fps, \(Int(frame.milliseconds)) ms this frame, slowest \(Int(self.slowest)) ms, \(confirmed.count) people")
            slowest = 0
        }
        DispatchQueue.main.async {
            self.lastFrame = Date()
            self.onFrame?(frame)
        }
    }

    private struct Detection {
        var rect: CGRect
        var face: CGRect?
        var distance: Double
    }

    /// Everyone visible in this frame, with a distance for each.
    /// Pinhole camera: distance = focal length × real size ÷ size in pixels.
    private func detections(bodies: [VNHumanObservation], faces: [VNFaceObservation], poses: [VNHumanBodyPoseObservation],
                            width: Double, height: Double) -> [Detection] {
        let focal = (width / 2) / tan(Self.fieldOfView / 2 * .pi / 180)
        let shoulders = poses.compactMap { shoulderLine($0, width: width, height: height) }
        var faceBoxes = faces.map(\.boundingBox)

        var found: [Detection] = bodies.map { body in
            let box = body.boundingBox
            var distance = focal * Self.upperBodyWidth / max(1, box.width * width)
            // Shoulders and faces are better rulers. Take whichever says closest, so it never under-warns.
            if let line = shoulders.first(where: { box.contains($0.mid) }) {
                distance = min(distance, focal * Self.shoulderWidth / max(1, line.pixels))
            }
            var face: CGRect?
            if let i = faceBoxes.firstIndex(where: { box.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
                let match = faceBoxes.remove(at: i)
                face = match
                distance = min(distance, focal * Self.faceWidth / max(1, match.width * width))
            }
            return Detection(rect: box, face: face, distance: distance)
        }
        // A face without a body around it, like someone leaning in from the edge of the picture.
        for face in faceBoxes {
            let rect = CGRect(x: face.midX - face.width * 1.5, y: face.minY - face.height * 1.6,
                              width: face.width * 3, height: face.height * 2.8)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            found.append(Detection(rect: rect, face: face, distance: focal * Self.faceWidth / max(1, face.width * width)))
        }
        return found.filter { detection in !options.ignored.contains { overlap($0, detection.rect) > 0.4 } }
    }

    /// Matches this frame's detections to the people already being followed.
    private func follow(_ found: [Detection], now: CFTimeInterval) {
        var unmatched = Set(tracks.indices)
        for detection in found.sorted(by: { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }) {
            let best = unmatched.max { sameness(tracks[$0].rect, detection.rect) < sameness(tracks[$1].rect, detection.rect) }
            guard let i = best, sameness(tracks[i].rect, detection.rect) > 0.05 else {
                tracks.append(Person(id: nextID, rect: detection.rect, face: detection.face,
                                     distance: detection.distance, lastSeen: now))
                nextID += 1
                continue
            }
            unmatched.remove(i)
            let previous = tracks[i].distance
            let elapsed = max(0.01, now - tracks[i].lastSeen)
            tracks[i].distance = previous * 0.4 + detection.distance * 0.6
            let measured = max(-8, min(8, (previous - tracks[i].distance) / elapsed))
            tracks[i].speed = tracks[i].speed * 0.6 + measured * 0.4
            tracks[i].rect = detection.rect
            tracks[i].face = detection.face
            tracks[i].lastSeen = now
            tracks[i].frames += 1
        }
        for i in unmatched { tracks[i].face = nil }
        // Forget anyone not seen for a moment.
        tracks.removeAll { now - $0.lastSeen > 0.6 }

        // You're whoever sits at desk distance. Once someone has that spot they keep it,
        // so a person leaning over your shoulder can't take it from you.
        let keeper = tracks.firstIndex { $0.atDesk && $0.distance < Self.deskDistance + 0.3 }
        for i in tracks.indices { tracks[i].atDesk = false }
        if options.testMode { return }
        if let keeper {
            tracks[keeper].atDesk = true
        } else if let nearest = tracks.indices.filter({ tracks[$0].frames >= 3 }).min(by: { tracks[$0].distance < tracks[$1].distance }),
                  tracks[nearest].distance < Self.deskDistance {
            tracks[nearest].atDesk = true
        }
    }

    /// How likely two boxes are the same person: how much they overlap, plus how close their centers are.
    private func sameness(_ a: CGRect, _ b: CGRect) -> Double {
        overlap(a, b) + max(0, 0.15 - hypot(a.midX - b.midX, a.midY - b.midY))
    }

    /// Checks faces against the People folder. New faces are checked every frame until they're settled,
    /// then rechecked every half second or so.
    private func identify(in image: CIImage) {
        guard !faces.isEmpty else {
            for i in tracks.indices { tracks[i].identity = .unknown }
            return
        }
        let due = tracks.indices
            .filter { tracks[$0].face != nil && (tracks[$0].votes.count < 3 || frameIndex - tracks[$0].lastCheck >= 15) }
            .sorted { tracks[$0].distance < tracks[$1].distance }
            .prefix(3)
        for i in due {
            guard let face = tracks[i].face, let print = faces.faceprint(image, face: face, context: ciContext),
                  let match = faces.match(print, tolerance: options.tolerance) else { continue }
            tracks[i].lastCheck = frameIndex
            tracks[i].match = match.label
            tracks[i].votes.append(match.name)
            if tracks[i].votes.count > 6 { tracks[i].votes.removeFirst() }
        }
        for i in tracks.indices { tracks[i].identity = decide(tracks[i]) }
    }

    /// Someone counts as a person you know after two matching checks that outnumber the misses.
    /// They go back to unknown after four misses in a row.
    private func decide(_ person: Person) -> Identity {
        let tally = Dictionary(person.votes.compactMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        var identity = person.identity
        if let best = tally.max(by: { $0.value < $1.value }), best.value >= 2, best.value * 2 > person.votes.count {
            identity = best.key == FaceLibrary.ownerName ? .owner : .known(best.key)
        } else if person.votes.count >= 4, person.votes.suffix(4).allSatisfy({ $0 == nil }) {
            identity = .unknown
        }
        // In test mode you get treated like anyone else you don't know.
        return options.testMode && identity == .owner ? .unknown : identity
    }

    /// Saves face photos for "Learn My Face" and "Add Someone You Know".
    private func saveCapture(from image: CIImage, now: CFTimeInterval) {
        guard var job = capture else { return }
        if job.started == nil { job.started = now }
        if now - (job.started ?? now) > 25 {
            capture = nil
            let (saved, total, progress) = (job.saved, job.total, job.progress)
            DispatchQueue.main.async { progress(saved, total, true) }
            return
        }
        capture = job
        guard now - job.lastSaved > 0.35 else { return }

        let visible = tracks.filter { $0.face != nil && $0.frames >= 2 }
        let target = job.owner
            ? (visible.first { $0.atDesk } ?? visible.min { $0.distance < $1.distance })
            : visible.filter { !$0.atDesk && $0.identity != .owner }.min { $0.distance < $1.distance }
        guard let face = target?.face, faces.save(image, face: face, name: job.name, context: ciContext) else { return }

        job.saved += 1
        job.lastSaved = now
        let finished = job.saved >= job.total
        capture = finished ? nil : job
        let (saved, total, progress) = (job.saved, job.total, job.progress)
        DispatchQueue.main.async { progress(saved, total, finished) }
    }

    /// Midpoint (normalized) and length in pixels of the line between someone's shoulders.
    private func shoulderLine(_ pose: VNHumanBodyPoseObservation, width: Double, height: Double) -> (mid: CGPoint, pixels: Double)? {
        guard let left = try? pose.recognizedPoint(.leftShoulder), let right = try? pose.recognizedPoint(.rightShoulder),
              left.confidence > 0.3, right.confidence > 0.3 else { return nil }
        let dx = (left.location.x - right.location.x) * width
        let dy = (left.location.y - right.location.y) * height
        let mid = CGPoint(x: (left.location.x + right.location.x) / 2, y: (left.location.y + right.location.y) / 2)
        return (mid, hypot(dx, dy))
    }
}

/// Intersection over union of two boxes.
func overlap(_ a: CGRect, _ b: CGRect) -> Double {
    let i = a.intersection(b)
    guard !i.isNull else { return 0 }
    let shared = i.width * i.height
    return shared / (a.width * a.height + b.width * b.height - shared)
}
