import SwiftUI
import AVFoundation

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    private let overlayLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        overlayLayer.strokeColor = UIColor.red.cgColor
        overlayLayer.fillColor = UIColor.clear.cgColor
        overlayLayer.lineWidth = 3
        layer.addSublayer(overlayLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlayLayer.frame = bounds
    }

    /// Visionの正規化座標(左下原点)の矩形をプレビュー座標に正確に変換して描画
    func update(box: CGRect?) {
        guard let b = box else {
            overlayLayer.path = nil
            return
        }
        // Vision(左下原点) → メタデータ正規化座標(左上原点)へ変換
        let metadataRect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        // プレビュー座標へ（AspectFill/回転補正はPreviewLayerが担当）
        let layerRect = videoPreviewLayer.layerRectConverted(fromMetadataOutputRect: metadataRect)
        overlayLayer.path = UIBezierPath(rect: layerRect).cgPath
    }
}
