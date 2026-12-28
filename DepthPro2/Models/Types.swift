import Foundation
import CoreML
import CoreGraphics

enum ModelResolution: String, CaseIterable, Identifiable, Sendable {
    case r640x360 = "res_640x360"
    case r854x480 = "res_854x480"
    var id: String { rawValue }
    var width: Int { self == .r640x360 ? 640 : 854 }
    var height: Int { self == .r640x360 ? 360 : 480 }
    var label: String { "\(width)×\(height)" }
}

enum ComputeChoice: String, CaseIterable, Identifiable, Sendable {
    case cpuAndGPU, all, cpuAndNeuralEngine, cpuOnly
    var id: String { rawValue }
    var units: MLComputeUnits {
        switch self {
        case .cpuAndGPU: .cpuAndGPU
        case .all: .all
        case .cpuAndNeuralEngine: .cpuAndNeuralEngine
        case .cpuOnly: .cpuOnly
        }
    }
    var label: String {
        switch self {
        case .cpuAndGPU: "CPU + GPU"
        case .all: "All (ANE含む)"
        case .cpuAndNeuralEngine: "CPU + Neural Engine"
        case .cpuOnly: "CPUのみ"
        }
    }
}

enum DisplayMode: String, CaseIterable, Identifiable, Sendable {
    case color, grayscale, blend, split
    var id: String { rawValue }
    var label: String {
        switch self {
        case .color: "カラー"
        case .grayscale: "グレースケール"
        case .blend: "ブレンド"
        case .split: "分割比較"
        }
    }
}

/// メートル深度マップ（行優先、幅×高さ）
struct DepthMap: Sendable {
    let width: Int
    let height: Int
    let meters: [Float] // Z距離
    func depth(atNormalizedX x: Double, y: Double) -> Float? {
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        let px = min(width - 1, max(0, Int(x * Double(width))))
        let py = min(height - 1, max(0, Int(y * Double(height))))
        let v = meters[py * width + px]
        return v.isFinite ? v : nil
    }
}

struct InferenceStats: Sendable {
    var milliseconds: Double = 0
    var fps: Double = 0
    var memoryMB: Double = 0
}

enum DepthError: LocalizedError {
    case modelMissing(String)
    case modelLoadFailed(String)
    case invalidInput
    case predictionFailed(String)
    var errorDescription: String? {
        switch self {
        case .modelMissing(let n): "モデル \(n) がアプリに含まれていません"
        case .modelLoadFailed(let m): "モデル読み込み失敗: \(m)"
        case .invalidInput: "入力フレームが不正です"
        case .predictionFailed(let m): "推論失敗: \(m)"
        }
    }
}
