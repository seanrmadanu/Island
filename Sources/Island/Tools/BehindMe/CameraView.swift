import AppKit
import AVFoundation
import SwiftUI

/// Live camera picture with a box around everyone it sees. Handy for checking it works,
/// seeing how well faces match, and spotting posters to ignore.
final class CameraViewModel: ObservableObject {
    struct Box: Identifiable {
        let id: Int
        let rect: CGRect   // Vision's normalized box (origin bottom-left)
        let label: String
        let detail: String
        let color: Color
    }

    @Published var boxes: [Box] = []
    @Published var stats = ""
}

struct CameraView: View {
    let session: AVCaptureSession
    @ObservedObject var model: CameraViewModel

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PreviewLayer(session: session)
            GeometryReader { geo in
                ForEach(model.boxes) { box in
                    let frame = CGRect(x: box.rect.minX * geo.size.width,
                                       y: (1 - box.rect.maxY) * geo.size.height,
                                       width: box.rect.width * geo.size.width,
                                       height: box.rect.height * geo.size.height)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(box.color, lineWidth: 3)
                        .frame(width: frame.width, height: frame.height)
                        .overlay(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(box.label).font(.system(size: 13, weight: .semibold, design: .rounded))
                                if !box.detail.isEmpty {
                                    Text(box.detail).font(.system(size: 10, design: .monospaced))
                                }
                            }
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(box.color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .foregroundStyle(.black)
                            .fixedSize()
                            .alignmentGuide(.top) { $0[.bottom] + 2 }
                        }
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            Text(model.stats)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .foregroundStyle(.white)
                .padding(8)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(minWidth: 480, minHeight: 270)
        .background(Color.black)
    }
}

/// The camera's own 30 fps preview, straight from the capture session.
private struct PreviewLayer: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        // Unmirrored, so the boxes from Vision line up with the picture.
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
