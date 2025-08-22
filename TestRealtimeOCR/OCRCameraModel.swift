import Foundation
import AVFoundation
import Vision
import SwiftUI

final class OCRCameraModel: NSObject, ObservableObject {
    // UIへ公開
    @Published var currentText: String = ""
    @Published var currentBox: CGRect? = nil             // Vision正規化座標（0..1）
    @Published var currentVideoOrientation: AVCaptureVideoOrientation = .portrait

    // カメラ
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "ocr.session.queue")
    private var activeDevice: AVCaptureDevice?

    // Vision リクエスト
    private lazy var textRequest: VNRecognizeTextRequest = {
        let req = VNRecognizeTextRequest(completionHandler: self.handleRecognizedText)
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ja-JP", "en-US"]
        req.usesLanguageCorrection = true

        // ▼より新しいリビジョンに（OSに合わせて）
        if #available(iOS 17.0, *) {
            req.revision = VNRecognizeTextRequestRevision3
        } else if #available(iOS 16.0, *) {
            req.revision = VNRecognizeTextRequestRevision2
        }

        // ▼小さめ文字も拾いやすく
        req.minimumTextHeight = 0.012

        // ▼ROIは全画面（必要に応じて上部帯などに調整可）
        req.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
        return req
    }()

    // 起動/停止
    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.inputs.isEmpty { self.configureSession() }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    func stop() {
        sessionQueue.async { [weak self] in self?.session.stopRunning() }
    }

    // セッション構成
    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720 // リアルタイム性重視

        // 入力（超広角優先、なければ広角）
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration(); return
        }
        session.addInput(input)
        self.activeDevice = device

        // 近距離向けAF/AE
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
            // 軽いズームで文字サイズを確保
            let desiredZoom: CGFloat = 1.6
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 2.0)
            device.videoZoomFactor = min(max(1.0, desiredZoom), maxZoom)
            device.unlockForConfiguration()
        } catch {}

        // 出力（フレーム取得）
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let outputQueue = DispatchQueue(label: "ocr.video.output.queue")
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard session.canAddOutput(output) else { session.commitConfiguration(); return }
        session.addOutput(output)

        // 向き/ミラー固定（プレビュー側と一致させる）
        if let conn = output.connection(with: .video) {
            conn.videoOrientation = .portrait
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = false
            }
            DispatchQueue.main.async { [weak self] in
                self?.currentVideoOrientation = conn.videoOrientation
            }
        }

        session.commitConfiguration()
    }
}

// MARK: - フレーム → Vision 実行
extension OCRCameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let orientation = Self.cgImageOrientation(
            for: activeDevice?.position ?? .back,
            videoOrientation: connection.videoOrientation,
            isMirrored: connection.isVideoMirrored
        )
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                            orientation: orientation,
                                            options: [:])
        do { try handler.perform([textRequest]) } catch {}
    }
}

// MARK: - Vision コールバック（最上段→その中で最左）
extension OCRCameraModel {
    /// EXIF方向のマッピング（左右反転対策を反映）
    fileprivate static func cgImageOrientation(
        for position: AVCaptureDevice.Position,
        videoOrientation: AVCaptureVideoOrientation,
        isMirrored: Bool
    ) -> CGImagePropertyOrientation {
        switch (position, videoOrientation) {
        // 背面（portrait は .left にする）※従来 .right だと左右反転の症状が出るケースあり
        case (.back, .portrait): return .left
        case (.back, .portraitUpsideDown): return .right
        case (.back, .landscapeRight): return .up
        case (.back, .landscapeLeft):  return .down

        // 前面カメラ（ミラー有無に応じて）
        case (.front, .portrait): return isMirrored ? .rightMirrored : .right
        case (.front, .portraitUpsideDown): return isMirrored ? .leftMirrored : .left
        case (.front, .landscapeRight): return isMirrored ? .downMirrored : .down
        case (.front, .landscapeLeft):  return isMirrored ? .upMirrored   : .up
        @unknown default: return .left
        }
    }

    fileprivate func handleRecognizedText(request: VNRequest, error: Error?) {
        guard let results = request.results else {
            DispatchQueue.main.async { self.currentText = ""; self.currentBox = nil }
            return
        }

        let observations = results.compactMap { $0 as? VNRecognizedTextObservation }

        // 観測 → 候補化（極小・空文字を除外）
        struct Candidate { let obs: VNRecognizedTextObservation; let text: VNRecognizedText }
        var candidates: [Candidate] = []
        candidates.reserveCapacity(observations.count)

        let minArea: CGFloat = 0.002 // 画面比での最小面積（ノイズ抑制）
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let area = obs.boundingBox.width * obs.boundingBox.height
            guard !s.isEmpty, area >= minArea else { continue }
            candidates.append(.init(obs: obs, text: top))
        }

        guard !candidates.isEmpty else {
            DispatchQueue.main.async { self.currentText = ""; self.currentBox = nil }
            return
        }

        // === 最上段 → その中で最左 ===
        // 上にあるほど maxY が大きい（Vision正規化座標は左下原点）
        let heights = candidates.map { $0.obs.boundingBox.height }.sorted()
        let medianH = heights[heights.count/2]
        let epsilon: CGFloat = max(0.015, min(0.06, medianH * 0.8)) // 行束ね幅の自動調整

        let maxTopY = candidates.map { $0.obs.boundingBox.maxY }.max()!
        let topRow = candidates.filter { (maxTopY - $0.obs.boundingBox.maxY) <= epsilon }
        let best = topRow.min { $0.obs.boundingBox.minX < $1.obs.boundingBox.minX }

        DispatchQueue.main.async {
            self.currentText = best?.text.string ?? ""
            self.currentBox  = best?.obs.boundingBox
        }
    }
}
