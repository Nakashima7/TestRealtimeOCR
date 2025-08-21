import SwiftUI
import AVFoundation

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var box: CGRect?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        // プレビュー層の接続の向き/ミラーを明示（出力側と一致させる）
        if let conn = view.videoPreviewLayer.connection {
            conn.videoOrientation = .portrait
            conn.isVideoMirrored = false
        }
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.update(box: box)
    }
}
