import SwiftUI
import AVFoundation
import Vision

final class OCRCameraModel: NSObject, ObservableObject {
    // 公開プロパティ（UI とバインディング）
    @Published var currentText: String = ""
    @Published var currentBox: CGRect? = nil

    // カメラ関連
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "ocr.session.queue")
    private var activeDevice: AVCaptureDevice?

    // Vision リクエスト（使い回し）
    private lazy var textRequest: VNRecognizeTextRequest = {
        let req = VNRecognizeTextRequest(completionHandler: self.handleRecognizedText)
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ja-JP", "en-US"]
        req.usesLanguageCorrection = true
        return req
    }()

    // キャプチャ開始/停止
    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.inputs.isEmpty { self.configureSession() }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    // セッション構成
    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720 // 認識高速化のため解像度を抑える

        // 入力（至近距離向け：超広角を優先し、無ければ広角）
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        self.activeDevice = device

        // 近距離向けのフォーカス/露出設定
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isAutoFocusRangeRestrictionSupported { device.autoFocusRangeRestriction = .near }
            device.isSmoothAutoFocusEnabled = device.isSmoothAutoFocusSupported
            device.isSubjectAreaChangeMonitoringEnabled = true
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            let desiredZoom: CGFloat = 1.6
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 2.0)
            device.videoZoomFactor = min(max(1.0, desiredZoom), maxZoom)
            device.unlockForConfiguration()
        } catch {
            // エラー処理は要件により省略
        }

        // 出力（フレーム取得）
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let outputQueue = DispatchQueue(label: "ocr.video.output.queue")
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        // 以降、接続の向きを portrait に固定（プレビュー側と一致）
        output.connection(with: .video)?.videoOrientation = .portrait
        output.connection(with: .video)?.isVideoMirrored = false

        session.commitConfiguration()
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
extension OCRCameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // プレビューと同じ向きになるように、接続情報から EXIF を算出
        let videoOrientation = connection.videoOrientation
        let isMirrored = connection.isVideoMirrored
        let position = activeDevice?.position ?? .back
        let orientation = Self.cgImageOrientation(for: position, videoOrientation: videoOrientation, isMirrored: isMirrored)
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([textRequest])
        } catch {
            // エラー処理不要の要件
        }
    }
}

// MARK: - Vision コールバック（中央に最も近い1件を選択）
extension OCRCameraModel {
    /// AVCapture と Vision で座標系のズレが出ないように EXIF 方向を厳密に算出
    fileprivate static func cgImageOrientation(for position: AVCaptureDevice.Position, videoOrientation: AVCaptureVideoOrientation, isMirrored: Bool) -> CGImagePropertyOrientation {
        switch (position, videoOrientation) {
        case (.back, .portrait): return .right
        case (.back, .portraitUpsideDown): return .left
        case (.back, .landscapeRight): return .down
        case (.back, .landscapeLeft): return .up
        case (.front, .portrait): return isMirrored ? .leftMirrored : .left
        case (.front, .portraitUpsideDown): return isMirrored ? .rightMirrored : .right
        case (.front, .landscapeRight): return isMirrored ? .upMirrored : .up
        case (.front, .landscapeLeft): return isMirrored ? .downMirrored : .down
        @unknown default: return .right
        }
    }

    fileprivate func handleRecognizedText(request: VNRequest, error: Error?) {
        guard let results = request.results else {
            DispatchQueue.main.async {
                self.currentText = ""
                self.currentBox = nil
            }
            return
        }

        let observations = results.compactMap { $0 as? VNRecognizedTextObservation }

        // 候補抽出（極小・空文字は除外）
        struct Candidate { let obs: VNRecognizedTextObservation; let text: VNRecognizedText }
        let minArea: CGFloat = 0.002
        let candidates: [Candidate] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let area = obs.boundingBox.width * obs.boundingBox.height
            guard !s.isEmpty, area >= minArea else { return nil }
            return Candidate(obs: obs, text: top)
        }

        guard !candidates.isEmpty else {
            DispatchQueue.main.async {
                self.currentText = ""
                self.currentBox = nil
            }
            return
        }

        // 画面中心に最も近い候補を選択
        let center = CGPoint(x: 0.5, y: 0.5)
        let best = candidates.min { a, b in
            let ca = CGPoint(x: a.obs.boundingBox.midX, y: a.obs.boundingBox.midY)
            let cb = CGPoint(x: b.obs.boundingBox.midX, y: b.obs.boundingBox.midY)
            return squaredDistance(ca, center) < squaredDistance(cb, center)
        }

        DispatchQueue.main.async {
            self.currentText = best?.text.string ?? ""
            self.currentBox = best?.obs.boundingBox
        }
    }
}

// MARK: - 小物ユーティリティ
private func squaredDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = a.x - b.x
    let dy = a.y - b.y
    return dx*dx + dy*dy
}
