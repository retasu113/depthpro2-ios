import Foundation
import CoreML
import CoreVideo
import Accelerate
import CoreImage

/// Depth Pro 2 Core ML ステートフル推論エンジン。
/// MLModel / MLState はこの actor 内でのみ触る。
actor DepthEngine {
    private var model: MLModel?
    private var state: MLState?
    private(set) var resolution: ModelResolution = .r640x360
    private var compute: ComputeChoice = .cpuAndGPU
    private var modelName = "depthpro2-s_w4"

    var isLoaded: Bool { model != nil }

    /// バンドル内の .mlmodelc（Xcodeが .mlpackage をコンパイルしたもの）を優先し、
    /// 無ければ .mlpackage を MLModel.compileModel でコンパイルする。
    func load(modelName: String, resolution: ModelResolution, compute: ComputeChoice) throws {
        self.modelName = modelName
        self.resolution = resolution
        self.compute = compute
        let config = MLModelConfiguration()
        config.computeUnits = compute.units
        config.functionName = resolution.rawValue
        let bundle = Bundle.main
        let url: URL
        if let compiled = bundle.url(forResource: modelName, withExtension: "mlmodelc") {
            url = compiled
        } else if let pkg = bundle.url(forResource: modelName, withExtension: "mlpackage") {
            do { url = try MLModel.compileModel(at: pkg) }
            catch { throw DepthError.modelLoadFailed(error.localizedDescription) }
        } else if FileManager.default.fileExists(atPath: ModelDownloader.installedURL(modelName).path) {
            url = ModelDownloader.installedURL(modelName)
        } else {
            throw DepthError.modelMissing("\(modelName).mlpackage")
        }
        do {
            model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            throw DepthError.modelLoadFailed(error.localizedDescription)
        }
        resetState()
    }

    /// 新しい動画・カメラ切替・解像度変更・静止画切替時に必ず呼ぶ。
    func resetState() {
        state = model?.makeState()
    }

    func unload() {
        model = nil
        state = nil
    }

    /// CVPixelBuffer (BGRA) → Float16 MLMultiArray (1,3,H,W) RGB [0,1]
    /// vImage でリサイズ＋チャンネル分離＋Float16変換を行う。
    /// ARKitのYCbCrなどBGRA以外の入力をBGRAへ変換する
    static func bgra(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        if CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA { return source }
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source),
                            kCVPixelFormatType_32BGRA, nil, &out)
        guard let out else { throw DepthError.invalidInput }
        CIContext().render(CIImage(cvPixelBuffer: source), to: out)
        return out
    }

    static func makeTensor(from source: CVPixelBuffer, width: Int, height: Int) throws -> MLMultiArray {
        let pixelBuffer = try bgra(source)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { throw DepthError.invalidInput }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let srcRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        var src = vImage_Buffer(data: base, height: vImagePixelCount(srcH),
                                width: vImagePixelCount(srcW), rowBytes: srcRow)
        // BGRA 8bit → リサイズ
        let resized = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
        defer { resized.deallocate() }
        var dst = vImage_Buffer(data: resized, height: vImagePixelCount(height),
                                width: vImagePixelCount(width), rowBytes: width * 4)
        let err = vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
        guard err == kvImageNoError else { throw DepthError.invalidInput }

        // BGRA → planar RGB Float32 [0,1]
        let planeCount = width * height
        let planarF = UnsafeMutablePointer<Float>.allocate(capacity: planeCount * 3)
        defer { planarF.deallocate() }
        var planes: [vImage_Buffer] = (0..<3).map {
            vImage_Buffer(data: planarF + $0 * planeCount,
                          height: vImagePixelCount(height),
                          width: vImagePixelCount(width),
                          rowBytes: width * MemoryLayout<Float>.size)
        }
        // vImageConvert_BGRA8888toPlanarF は B,G,R,A の順に分離する
        var alpha = vImage_Buffer()
        let alphaBuf = UnsafeMutablePointer<Float>.allocate(capacity: planeCount)
        defer { alphaBuf.deallocate() }
        alpha = vImage_Buffer(data: alphaBuf, height: vImagePixelCount(height),
                              width: vImagePixelCount(width),
                              rowBytes: width * MemoryLayout<Float>.size)
        // BGRA -> ARGB にチャンネル並べ替えしてから PlanarF へ
        let argb = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
        defer { argb.deallocate() }
        var argbBuf = vImage_Buffer(data: argb, height: vImagePixelCount(height),
                                    width: vImagePixelCount(width), rowBytes: width * 4)
        let permuteMap: [UInt8] = [3, 2, 1, 0]
        let e1 = vImagePermuteChannels_ARGB8888(&dst, &argbBuf, permuteMap,
                                                vImage_Flags(kvImageNoFlags))
        guard e1 == kvImageNoError else { throw DepthError.invalidInput }
        let maxF: [Float] = [1, 1, 1, 1]
        let minF: [Float] = [0, 0, 0, 0]
        var destR = planes[0], destG = planes[1], destB = planes[2]
        let e2 = vImageConvert_ARGB8888toPlanarF(&argbBuf, &alpha, &destR, &destG, &destB,
                                                 maxF, minF, vImage_Flags(kvImageNoFlags))
        guard e2 == kvImageNoError else { throw DepthError.invalidInput }

        // Float32 planar → Float16 MLMultiArray (1,3,H,W)
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: width)],
                                     dataType: .float16)
        // 行パディングがあり得るのでストライドに従って書き込む
        array.withUnsafeMutableBytes { raw, strides in
            let out = raw.baseAddress!.assumingMemoryBound(to: Float16.self)
            for c in 0..<3 {
                for y in 0..<height {
                    for x in 0..<width {
                        out[c * strides[1] + y * strides[2] + x * strides[3]] =
                            Float16(planarF[c * planeCount + y * width + x])
                    }
                }
            }
        }
        return array
    }

    /// 1フレーム推論。fPx は入力フレーム基準の焦点距離(px)。
    func predict(pixelBuffer: CVPixelBuffer, focalPx: Double) throws -> (DepthMap, Double) {
        guard let model, let state else { throw DepthError.modelMissing(modelName) }
        let w = resolution.width, h = resolution.height
        let tensor = try Self.makeTensor(from: pixelBuffer, width: w, height: h)
        let input = try MLDictionaryFeatureProvider(dictionary: ["frame": MLFeatureValue(multiArray: tensor)])
        let start = CFAbsoluteTimeGetCurrent()
        let output: MLFeatureProvider
        do {
            output = try model.prediction(from: input, using: state)
        } catch {
            throw DepthError.predictionFailed(error.localizedDescription)
        }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard let inv = output.featureValue(for: "inverse_depth")?.multiArrayValue else {
            throw DepthError.predictionFailed("inverse_depth がありません")
        }
        // depth_m = f_px / (W * inverse_depth)
        var meters = [Float](repeating: .infinity, count: w * h)
        let strides = inv.strides.map(\.intValue)
        let rowStride = strides[strides.count - 2], colStride = strides[strides.count - 1]
        func fill<T: BinaryFloatingPoint>(_ buf: UnsafeBufferPointer<T>) {
            for i in 0..<(w * h) {
                let v = Double(buf[(i / w) * rowStride + (i % w) * colStride])
                if v > 1e-6, v.isFinite {
                    meters[i] = Float(focalPx / (Double(w) * v))
                }
            }
        }
        switch inv.dataType {
        case .float16: inv.withUnsafeBufferPointer(ofType: Float16.self) { fill($0) }
        case .float32: inv.withUnsafeBufferPointer(ofType: Float.self) { fill($0) }
        case .double: inv.withUnsafeBufferPointer(ofType: Double.self) { fill($0) }
        default: throw DepthError.predictionFailed("未対応の出力型: \(inv.dataType)")
        }
        return (DepthMap(width: w, height: h, meters: meters), ms)
    }
}
