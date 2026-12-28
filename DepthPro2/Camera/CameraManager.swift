import Foundation
import AVFoundation
import CoreVideo

/// AVCaptureSession 管理。フレームはコールバックで渡し、推論中は破棄する。
final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera.queue")
    private var output: AVCaptureVideoDataOutput?
    private var device: AVCaptureDevice?
    /// (pixelBuffer, fx[元フレーム基準], frameWidth) — 推論側でスケーリングする
    var onFrame: (@Sendable (CVPixelBuffer, Double, Int) -> Void)?
    private(set) var isRunning = false

    func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func configure(position: AVCaptureDevice.Position = .back) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1280x720
        for input in session.inputs { session.removeInput(input) }
        for out in session.outputs { session.removeOutput(out) }
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            throw DepthError.invalidInput
        }
        device = dev
        let input = try AVCaptureDeviceInput(device: dev)
        guard session.canAddInput(input) else { throw DepthError.invalidInput }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(out) else { throw DepthError.invalidInput }
        session.addOutput(out)
        output = out
        if let conn = out.connection(with: .video) {
            if conn.isCameraIntrinsicMatrixDeliverySupported {
                conn.isCameraIntrinsicMatrixDeliveryEnabled = true
            }
            // 横長16:9入力に合わせる（縦持ち時は回転して横長フレームにする）
            if conn.isVideoRotationAngleSupported(0) { conn.videoRotationAngle = 0 }
        }
    }

    func start() {
        queue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
        isRunning = true
    }

    func stop() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
        isRunning = false
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let w = CVPixelBufferGetWidth(pb)
        var fx = Double(w) * 0.9 // フォールバック（内部パラメータ未取得時）
        if let att = CMGetAttachment(sampleBuffer,
                                     key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                     attachmentModeOut: nil) as? Data,
           att.count >= MemoryLayout<matrix_float3x3>.size {
            let m = att.withUnsafeBytes { $0.load(as: matrix_float3x3.self) }
            fx = Double(m.columns.0.x)
        }
        onFrame?(pb, fx, w)
    }
}
