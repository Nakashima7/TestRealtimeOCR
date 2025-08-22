import SwiftUI
import AVFoundation

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    private let overlayLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame); setup()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder); setup()
    }

    private func setup() {
        overlayLayer.strokeColor = UIColor.red.cgColor
        overlayLayer.fillColor = UIColor.clear.cgColor
        overlayLayer.lineWidth = 2.0
        overlayLayer.lineJoin = .round
        overlayLayer.lineCap  = .round
        overlayLayer.contentsScale = UIScreen.main.scale
        layer.addSublayer(overlayLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlayLayer.frame = bounds
    }

    /// Vision正規化矩形(左下原点) → メタデータ矩形(左上原点) → レイヤ矩形に一発変換
    func update(box: CGRect?) {
        guard let b = box else { overlayLayer.path = nil; return }

        // Vision(左下原点) → メタデータ(左上原点)
        let metadataRect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        // メタデータ矩形 → レイヤ座標（回転/アスペクト補正はPreviewLayerに任せる）
        let layerRect = videoPreviewLayer.layerRectConverted(fromMetadataOutputRect: metadataRect)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayLayer.path = UIBezierPath(rect: layerRect).cgPath
        CATransaction.commit()
    }
}
