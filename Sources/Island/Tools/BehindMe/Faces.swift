import AppKit
import CoreImage
import ImageIO
import Vision

/// The People folder: one subfolder per person, holding photos of their face.
/// The "Me" subfolder is you. Everyone else in there is someone you know.
final class FaceLibrary {
    static let ownerName = "Me"
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Behind Me/People", isDirectory: true)

    /// Result of comparing one face against everyone in the folder.
    struct Match {
        let name: String?   // who it is, or nil if nobody matched well enough
        let closest: String
        let score: Float    // lower is more alike
        let limit: Float    // the score needed to count as a match
        var label: String { String(format: "%@ %.2f/%.2f", closest, score, limit) }
    }

    /// Called on the main queue after the folder's contents change.
    var onChange: (() -> Void)?

    private struct Person {
        let name: String
        let prints: [VNFeaturePrintObservation]
    }

    private let lock = NSLock()
    private var people: [Person] = []
    private var spreads: [String: Float] = [:]   // how different one person's own photos are from each other
    private var fallbackSpread: Float = 0.4

    private let queue = DispatchQueue(label: "behindme.faces", qos: .utility)
    private let context = CIContext()
    private var signature = ""
    private var cache: [String: VNFeaturePrintObservation] = [:]
    private var timer: Timer?

    var summary: [(name: String, photos: Int)] {
        locked { people.map { ($0.name, $0.prints.count) } }.sorted { a, b in
            a.name == Self.ownerName || (b.name != Self.ownerName && a.name < b.name)
        }
    }
    var isEmpty: Bool { locked { people.isEmpty } }
    var knowsOwner: Bool { locked { people.contains { $0.name == Self.ownerName } } }

    func start() {
        try? FileManager.default.createDirectory(at: Self.folder.appendingPathComponent(Self.ownerName),
                                                 withIntermediateDirectories: true)
        reload()
        // Pick up photos dropped into the folder in Finder.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.reload() }
    }

    func reload() { queue.async { self.reloadIfChanged() } }

    // MARK: Matching

    /// A fingerprint of the face inside `face` (Vision's normalized box) in `image`.
    /// Nil when the face is too small to recognize reliably.
    func faceprint(_ image: CIImage, face: CGRect, context: CIContext) -> VNFeaturePrintObservation? {
        let extent = image.extent
        guard face.width * extent.width >= 40 else { return nil }
        let side = max(face.width * extent.width, face.height * extent.height) * 1.15
        let rect = CGRect(x: extent.minX + face.midX * extent.width - side / 2,
                          y: extent.minY + face.midY * extent.height - side / 2,
                          width: side, height: side).intersection(extent).integral
        guard let crop = context.createCGImage(image, from: rect) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        try? VNImageRequestHandler(cgImage: crop).perform([request])
        return request.results?.first
    }

    /// `tolerance` scales how far from a person's photos a face may be and still count as them.
    func match(_ print: VNFeaturePrintObservation, tolerance: Double) -> Match? {
        let (people, spreads, fallback) = locked { (self.people, self.spreads, self.fallbackSpread) }
        let scored: [(name: String, score: Float)] = people.compactMap { person in
            let nearest = person.prints.compactMap { distance(print, $0) }.sorted().prefix(3)
            guard !nearest.isEmpty else { return nil }
            return (person.name, nearest.reduce(0, +) / Float(nearest.count))
        }.sorted { $0.score < $1.score }
        guard let best = scored.first else { return nil }
        let limit = (spreads[best.name] ?? fallback) * Float(tolerance)
        // It also has to look clearly more like this person than like anyone else.
        let clearWinner = scored.count < 2 || best.score < scored[1].score * 0.9
        return Match(name: best.score <= limit && clearWinner ? best.name : nil,
                     closest: best.name, score: best.score, limit: limit)
    }

    // MARK: Saving photos from the camera

    /// Saves a photo of the face inside `face` into `name`'s folder.
    func save(_ image: CIImage, face: CGRect, name: String, context: CIContext) -> Bool {
        let extent = image.extent
        let side = max(face.width * extent.width, face.height * extent.height) * 2
        let rect = CGRect(x: extent.minX + face.midX * extent.width - side / 2,
                          y: extent.minY + face.midY * extent.height - side / 2,
                          width: side, height: side).intersection(extent).integral
        guard face.width * extent.width >= 60, let crop = context.createCGImage(image, from: rect) else { return false }

        let dir = Self.folder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("camera-\(Int(Date().timeIntervalSince1970 * 1000)).jpg")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, crop, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    // MARK: Loading the folder

    private func reloadIfChanged() {
        let files = imageFiles()
        let signature = files.map(\.key).joined(separator: "\n")
        guard signature != self.signature else { return }
        self.signature = signature

        var cache: [String: VNFeaturePrintObservation] = [:]
        var byName: [String: [VNFeaturePrintObservation]] = [:]
        for file in files {
            guard let print = self.cache[file.key] ?? photoFaceprint(file.url) else { continue }
            cache[file.key] = print
            byName[file.name, default: []].append(print)
        }
        self.cache = cache

        let people = byName.map { Person(name: $0.key, prints: $0.value) }
        var spreads: [String: Float] = [:]
        for person in people where person.prints.count >= 3 {
            spreads[person.name] = spread(of: person.prints)
        }
        let known = spreads.values.sorted()
        let fallback = known.isEmpty ? defaultSpread() : known[known.count / 2]

        locked {
            self.people = people
            self.spreads = spreads
            self.fallbackSpread = fallback
        }
        DispatchQueue.main.async { self.onChange?() }
    }

    private func imageFiles() -> [(name: String, url: URL, key: String)] {
        let fm = FileManager.default
        let extensions: Set = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]
        guard let folders = try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: .skipsHiddenFiles) else { return [] }
        var files: [(String, URL, String)] = []
        for folder in folders.sorted(by: { $0.path < $1.path })
        where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let photos = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: .skipsHiddenFiles)) ?? []
            for url in photos.sorted(by: { $0.path < $1.path }) where extensions.contains(url.pathExtension.lowercased()) {
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                files.append((folder.lastPathComponent, url, "\(url.path)|\(date.timeIntervalSince1970)"))
            }
        }
        return files
    }

    /// Finds the biggest face in a photo and fingerprints it.
    private func photoFaceprint(_ url: URL) -> VNFeaturePrintObservation? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: photo).perform([request])
        guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }
        return faceprint(CIImage(cgImage: photo), face: face.boundingBox, context: context)
    }

    /// Typical distance from each of a person's photos to their own closest other photos.
    private func spread(of prints: [VNFeaturePrintObservation]) -> Float {
        let values = prints.indices.map { i -> Float in
            let others = prints.indices.filter { $0 != i }.compactMap { distance(prints[i], prints[$0]) }.sorted().prefix(3)
            return others.isEmpty ? 0 : others.reduce(0, +) / Float(others.count)
        }.sorted()
        return values[values.count / 2]
    }

    /// A starting guess for people with only one or two photos. Newer fingerprints use a smaller scale.
    private func defaultSpread() -> Float {
        VNGenerateImageFeaturePrintRequest().revision >= 2 ? 0.4 : 10
    }

    private func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var result: Float = 0
        return (try? a.computeDistance(&result, to: b)) != nil ? result : nil
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
