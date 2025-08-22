import SwiftUI
import AVFoundation

struct ContentView: View {
    @StateObject private var ocr = OCRCameraModel()

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // プレビューは大きめ（左右の無駄余白なし）
                CameraPreview(session: ocr.session,
                              box: ocr.currentBox,
                              orientation: ocr.currentVideoOrientation)
                    .frame(width: geo.size.width, height: max(geo.size.height * 0.78, 300))
                    .clipped()

                // 最低限のテキストエリア（3行）
                Text(ocr.currentText)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .padding(12)
                    .background(Color(UIColor.secondarySystemBackground))
                    .cornerRadius(10)
                    .padding(.horizontal)
                    .padding(.top, 8)
            }
            .onAppear { ocr.start() }
            .onDisappear { ocr.stop() }
        }
    }
}
