import Foundation
import ARKit
import SceneKit
import simd

/// LiDAR非搭載iPhoneでも使えるスキャン:
/// ARKitワールドトラッキング（カメラ姿勢）+ Depth Pro 2深度を融合して点群を作る。
@MainActor
@Observable
final class ScanEngine: NSObject, ARSessionDelegate {
    let session = ARSession()
    var isScanning = false
    var pointCount = 0
    var status = "停止中"
    private(set) var points: [SIMD3<Float>] = []
    private(set) var colors: [SIMD3<Float>] = []
    private var lastCapture: CFAbsoluteTime = 0
    let fusion = VoxelFusion(voxelSize: 0.01)
    var isProcessing = false
    var onFrame: (@Sendable (CVPixelBuffer, Double, Int, simd_float4x4, simd_float3x3) -> Void)?

    func start() {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        session.delegate = self
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isScanning = true
        status = "スキャン中（ゆっくり動かして）"
    }

    func stop() {
        session.pause()
        isScanning = false
        finishProcessing()
    }

    /// スキャン終了後の補正処理: 外れ値除去 → 平滑化
    func finishProcessing() {
        isProcessing = true
        status = "補正処理中…"
        fusion.cleanup()
        fusion.smooth()
        points = fusion.fusedPoints
        colors = fusion.fusedColors
        pointCount = points.count
        isProcessing = false
        status = "処理完了（\(pointCount)点）"
    }

    func exportSTL() -> URL? {
        guard fusion.count > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("depthpro2-scan.stl")
        do {
            try fusion.exportSTL().write(to: url)
            return url
        } catch { return nil }
    }

    func exportOBJ() -> URL? {
        guard fusion.count > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("depthpro2-scan.obj")
        do {
            try fusion.exportOBJ().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    func clear() {
        points.removeAll()
        colors.removeAll()
        fusion.clear()
        pointCount = 0
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now = CFAbsoluteTimeGetCurrent()
        // 約2fpsで取り込む（推論負荷と点群密度のバランス）
        Task { @MainActor in
            guard self.isScanning, now - self.lastCapture > 0.5 else { return }
            self.lastCapture = now
            let pb = frame.capturedImage
            let w = CVPixelBufferGetWidth(pb)
            let fx = Double(frame.camera.intrinsics.columns.0.x)
            self.onFrame?(pb, fx, w, frame.camera.transform, frame.camera.intrinsics)
        }
    }

    /// 深度マップをカメラ姿勢で世界座標へ投影して点群に追加。
    /// intrinsics は capturedImage 基準。深度マップ解像度へスケーリングする。
    func integrate(depth: DepthMap, cameraTransform: simd_float4x4,
                   intrinsics: simd_float3x3, imageWidth: Int) {
        let scale = Float(depth.width) / Float(imageWidth)
        let fx = intrinsics.columns.0.x * scale
        let fy = intrinsics.columns.1.y * scale
        let cx = intrinsics.columns.2.x * scale
        let cy = intrinsics.columns.2.y * scale
        let step = 4 // 4px間引き
        var added: [SIMD3<Float>] = []
        var addedColors: [SIMD3<Float>] = []
        added.reserveCapacity(depth.width * depth.height / (step * step))
        for y in stride(from: 0, to: depth.height, by: step) {
            for x in stride(from: 0, to: depth.width, by: step) {
                let z = depth.meters[y * depth.width + x]
                guard z.isFinite, z > 0.2, z < 8 else { continue }
                // ARKitカメラ座標: x右, y上, z手前（-zが前方）
                let px = (Float(x) - cx) / fx * z
                let py = -(Float(y) - cy) / fy * z
                let local = SIMD4<Float>(px, py, -z, 1)
                let world = cameraTransform * local
                added.append(SIMD3<Float>(world.x, world.y, world.z))
                let t = min(max(1 - (z - 0.2) / 7.8, 0), 1)
                addedColors.append(SIMD3<Float>(t, 0.4, 1 - t))
            }
        }
        fusion.add(points: added, colors: addedColors)
        points = fusion.fusedPoints
        colors = fusion.fusedColors
        pointCount = points.count
        status = "スキャン中（\(pointCount)点）"
    }

    /// PLY形式で書き出し
    func exportPLY() -> URL? {
        guard !points.isEmpty else { return nil }
        var text = """
        ply
        format ascii 1.0
        element vertex \(points.count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
        for (p, c) in zip(points, colors) {
            text += String(format: "%.4f %.4f %.4f %d %d %d\n",
                           p.x, p.y, p.z,
                           Int(c.x * 255), Int(c.y * 255), Int(c.z * 255))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("depthpro2-scan.ply")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    /// SceneKit用ジオメトリ
    func makeGeometry() -> SCNGeometry? {
        guard !points.isEmpty else { return nil }
        let vertexData = points.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let vertexSource = SCNGeometrySource(data: vertexData, semantic: .vertex,
                                             vectorCount: points.count, usesFloatComponents: true,
                                             componentsPerVector: 3,
                                             bytesPerComponent: MemoryLayout<Float>.size,
                                             dataOffset: 0,
                                             dataStride: MemoryLayout<SIMD3<Float>>.size)
        let colorSource = SCNGeometrySource(data: colorData, semantic: .color,
                                            vectorCount: colors.count, usesFloatComponents: true,
                                            componentsPerVector: 3,
                                            bytesPerComponent: MemoryLayout<Float>.size,
                                            dataOffset: 0,
                                            dataStride: MemoryLayout<SIMD3<Float>>.size)
        let element = SCNGeometryElement(data: nil, primitiveType: .point,
                                         primitiveCount: points.count, bytesPerIndex: 4)
        element.pointSize = 3
        element.minimumPointScreenSpaceRadius = 1
        element.maximumPointScreenSpaceRadius = 6
        return SCNGeometry(sources: [vertexSource, colorSource], elements: [element])
    }
}
