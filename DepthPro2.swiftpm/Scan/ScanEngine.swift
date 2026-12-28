import Foundation
import ARKit
import SceneKit
import simd
import ModelIO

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
    let tsdf = TSDFVolume(voxelSize: 0.008)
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
        tsdf.cleanup()
        points = fusion.fusedPoints
        colors = fusion.fusedColors
        pointCount = points.count
        isProcessing = false
        status = "処理完了（\(pointCount)点）"
    }

    /// TSDFメッシュをUSDZで書き出し（AR Quick Look対応）
    func exportUSDZ() -> URL? {
        let mesh = tsdf.marchingCubes()
        guard !mesh.vertices.isEmpty else { return nil }
        let allocator = MDLMeshBufferDataAllocator()
        let vertexData = mesh.vertices.withUnsafeBufferPointer { Data(buffer: $0) }
        let normalData = mesh.normals.withUnsafeBufferPointer { Data(buffer: $0) }
        let indexData = mesh.indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let vertexBuffer = allocator.newBuffer(with: vertexData, type: .vertex)
        let normalBuffer = allocator.newBuffer(with: normalData, type: .vertex)
        let indexBuffer = allocator.newBuffer(with: indexData, type: .index)
        let descriptor = MDLVertexDescriptor()
        descriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition,
                                                      format: .float3, offset: 0, bufferIndex: 0)
        descriptor.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal,
                                                      format: .float3, offset: 0, bufferIndex: 1)
        descriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.size)
        descriptor.layouts[1] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.size)
        let submesh = MDLSubmesh(indexBuffer: indexBuffer, indexCount: mesh.indices.count,
                                 indexType: .uInt32, geometryType: .triangles, material: nil)
        let mdlMesh = MDLMesh(vertexBuffers: [vertexBuffer, normalBuffer],
                              vertexCount: mesh.vertices.count,
                              descriptor: descriptor, submeshes: [submesh])
        let asset = MDLAsset(bufferAllocator: allocator)
        asset.add(mdlMesh)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("depthpro2-scan.usdz")
        do {
            try asset.export(to: url)
            return url
        } catch { return nil }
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
        tsdf.clear()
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
                   intrinsics: simd_float3x3, imageWidth: Int,
                   colorBuffer: CVPixelBuffer? = nil) {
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
                // 深度エッジ（不連続）付近は誤差が大きいので除外
                let right = depth.meters[y * depth.width + min(x + step, depth.width - 1)]
                let down = depth.meters[min(y + step, depth.height - 1) * depth.width + x]
                if right.isFinite, abs(right - z) > 0.05 { continue }
                if down.isFinite, abs(down - z) > 0.05 { continue }
                // ARKitカメラ座標: x右, y上, z手前（-zが前方）
                let px = (Float(x) - cx) / fx * z
                let py = -(Float(y) - cy) / fy * z
                let local = SIMD4<Float>(px, py, -z, 1)
                let world = cameraTransform * local
                added.append(SIMD3<Float>(world.x, world.y, world.z))
                if let colorBuffer {
                    addedColors.append(Self.sampleColor(colorBuffer,
                        normalizedX: Float(x) / Float(depth.width),
                        normalizedY: Float(y) / Float(depth.height)))
                } else {
                    let t = min(max(1 - (z - 0.2) / 7.8, 0), 1)
                    addedColors.append(SIMD3<Float>(t, 0.4, 1 - t))
                }
            }
        }
        fusion.add(points: added, colors: addedColors)
        let camPos = SIMD3<Float>(cameraTransform.columns.3.x,
                                  cameraTransform.columns.3.y,
                                  cameraTransform.columns.3.z)
        for (pt, col) in zip(added, addedColors) {
            tsdf.integrate(point: pt, color: col, cameraPos: camPos)
        }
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

extension ScanEngine {
    /// YCbCr capturedImage からRGB色をサンプリング
    static func sampleColor(_ pb: CVPixelBuffer, normalizedX: Float, normalizedY: Float) -> SIMD3<Float> {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let px = min(w - 1, max(0, Int(normalizedX * Float(w))))
        let py = min(h - 1, max(0, Int(normalizedY * Float(h))))
        guard CVPixelBufferGetPlaneCount(pb) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else {
            return SIMD3<Float>(0.8, 0.8, 0.8)
        }
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let cRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
        let cPtr = cBase.assumingMemoryBound(to: UInt8.self)
        let y = Float(yPtr[py * yRow + px]) / 255
        let cb = Float(cPtr[(py / 2) * cRow + (px / 2) * 2]) / 255 - 0.5
        let cr = Float(cPtr[(py / 2) * cRow + (px / 2) * 2 + 1]) / 255 - 0.5
        let r = y + 1.402 * cr
        let g = y - 0.344 * cb - 0.714 * cr
        let b = y + 1.772 * cb
        return SIMD3<Float>(min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1))
    }
}
