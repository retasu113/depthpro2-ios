import Foundation
import AVFoundation
import UIKit
import ImageIO

enum MediaProcessor {
    /// 写真のEXIF 35mm換算焦点距離 → 入力幅基準 f_px。無ければ nil。
    static func focalPx(fromPhotoData data: Data, inputWidth: Int) -> Double? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let f35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double, f35 > 0
        else { return nil }
        // 35mm判: 対角43.27mm、横36mm。f_px = f35 / 36 * W
        return f35 / 36.0 * Double(inputWidth)
    }

    static func pixelBuffer(from image: UIImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard let pb, let cg = image.cgImage else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb),
                                  width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // アスペクトフィルでクロップ
        let iw = Double(cg.width), ih = Double(cg.height)
        let scale = max(Double(width) / iw, Double(height) / ih)
        let dw = iw * scale, dh = ih * scale
        ctx.draw(cg, in: CGRect(x: (Double(width) - dw) / 2, y: (Double(height) - dh) / 2,
                                width: dw, height: dh))
        return pb
    }

    /// 動画を順次読み込み、各フレームの深度画像をコールバックする。
    /// 単一MLStateを維持するため呼び出し前に engine.resetState() 済みであること。
    static func processVideo(url: URL, engine: DepthEngine,
                             resolution: ModelResolution,
                             onFrame: @Sendable (CGImage, DepthMap, Double) -> Void) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw DepthError.invalidInput }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        guard reader.startReading() else { throw DepthError.invalidInput }
        // 動画共通 f_px: 水平FOV約70度相当のフォールバック（EXIF無し）
        let fPx = Double(resolution.width) * 0.71
        while let sample = output.copyNextSampleBuffer() {
            guard let rawPb = CMSampleBufferGetImageBuffer(sample) else { continue }
            nonisolated(unsafe) let pb = rawPb
            let (map, _) = try await engine.predict(pixelBuffer: pb, focalPx: fPx)
            if let img = DepthRenderer.render(map, mode: .color, rangeMin: 0.2, rangeMax: 20) {
                onFrame(img, map, fPx)
            }
        }
    }
}
