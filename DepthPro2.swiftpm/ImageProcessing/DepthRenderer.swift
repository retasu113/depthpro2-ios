import Foundation
import CoreGraphics
import UIKit

enum DepthRenderer {
    /// 深度マップ → CGImage。rangeMin..rangeMax を 0..1 に正規化（近=1）。
    static func render(_ map: DepthMap, mode: DisplayMode,
                       rangeMin: Float, rangeMax: Float) -> CGImage? {
        let w = map.width, h = map.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let span = max(rangeMax - rangeMin, 0.01)
        for i in 0..<(w * h) {
            let d = map.meters[i]
            let t: Float // 1=近い, 0=遠い
            if d.isFinite {
                t = 1 - min(max((d - rangeMin) / span, 0), 1)
            } else { t = 0 }
            let (r, g, b): (UInt8, UInt8, UInt8)
            switch mode {
            case .grayscale:
                let v = UInt8(t * 255); (r, g, b) = (v, v, v)
            default:
                (r, g, b) = turbo(t)
            }
            pixels[i * 4] = r; pixels[i * 4 + 1] = g
            pixels[i * 4 + 2] = b; pixels[i * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Turbo風カラーマップ近似（近=赤、遠=青）
    static func turbo(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let x = Double(min(max(t, 0), 1))
        let r = 34.61 + x * (1172.33 + x * (-10793.56 + x * (33300.12 + x * (-38394.49 + x * 14825.05))))
        let g = 23.31 + x * (557.33 + x * (1225.33 + x * (-3574.96 + x * (1073.77 + x * 707.56))))
        let b = 27.2 + x * (3211.1 + x * (-15327.97 + x * (27814.0 + x * (-22569.18 + x * 6838.66))))
        func c(_ v: Double) -> UInt8 { UInt8(min(max(v, 0), 255)) }
        return (c(r), c(g), c(b))
    }

    static func pngData(_ image: CGImage) -> Data? {
        UIImage(cgImage: image).pngData()
    }
}
