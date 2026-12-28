import Foundation
import UIKit
import CoreGraphics
import CoreVideo
import Observation

@MainActor
@Observable
final class AppState {
    var resolution: ModelResolution = .r640x360
    var compute: ComputeChoice = .cpuAndGPU
    var modelName = "depthpro2-s_w4"
    var displayMode: DisplayMode = .color
    var rangeMin: Double = 0.2
    var rangeMax: Double = 20.0
    var blendAlpha: Double = 0.6
    var splitPosition: Double = 0.5
    var showHUD = true

    var modelLoaded = false
    var modelError: String?
    var stats = InferenceStats()
    var depthImage: CGImage?
    var sourceImage: CGImage?
    var currentDepth: DepthMap?
    var tappedDepth: Float?
    var tapPoint: CGPoint?
    var memoryWarning = false

    let downloader = ModelDownloader()
    let engine = DepthEngine()
    let camera = CameraManager()
    private var busy = false
    private var lastFrameTime: CFAbsoluteTime = 0

    init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.memoryWarning = true }
        }
    }

    func loadModel() async {
        do {
            try await engine.load(modelName: modelName, resolution: resolution, compute: compute)
            modelLoaded = true
            modelError = nil
        } catch {
            modelLoaded = false
            modelError = error.localizedDescription
        }
    }

    func reloadForSettingsChange() async {
        await engine.unload()
        modelLoaded = false
        await loadModel()
    }

    /// ライブフレーム処理。推論中なら破棄。
    func processLiveFrame(_ pb: CVPixelBuffer, fx: Double, frameWidth: Int) {
        guard modelLoaded, !busy else { return }
        busy = true
        let scale = Double(resolution.width) / Double(frameWidth)
        let fPx = fx * scale
        nonisolated(unsafe) let pb = pb
        Task {
            defer { busy = false }
            do {
                let (map, ms) = try await engine.predict(pixelBuffer: pb, focalPx: fPx)
                let now = CFAbsoluteTimeGetCurrent()
                if lastFrameTime > 0 {
                    stats.fps = 1.0 / max(now - lastFrameTime, 0.001)
                }
                lastFrameTime = now
                stats.milliseconds = ms
                stats.memoryMB = Self.residentMemoryMB()
                currentDepth = map
                depthImage = DepthRenderer.render(map, mode: displayMode,
                                                  rangeMin: Float(rangeMin),
                                                  rangeMax: Float(rangeMax))
                sourceImage = Self.cgImage(from: pb)
            } catch {
                modelError = error.localizedDescription
            }
        }
    }

    func rerender() {
        guard let map = currentDepth else { return }
        depthImage = DepthRenderer.render(map, mode: displayMode,
                                          rangeMin: Float(rangeMin),
                                          rangeMax: Float(rangeMax))
    }

    static func cgImage(from pb: CVPixelBuffer) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pb)
        return CIContext().createCGImage(ci, from: ci.extent)
    }

    static func residentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1_048_576
    }
}
