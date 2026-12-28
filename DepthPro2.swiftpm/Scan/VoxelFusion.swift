import Foundation
import simd

/// ボクセル融合 + 後処理（Scaniverse/Polycam方式の簡易版）
/// - 深度をボクセルグリッドに蓄積し、観測回数で平均化（ノイズ低減）
/// - スキャン終了後に: 外れ値除去 → 平滑化 → メッシュ化（ボクセル表面）
final class VoxelFusion {
    struct Voxel {
        var sum: SIMD3<Float> = .zero
        var colorSum: SIMD3<Float> = .zero
        var count: Int = 0
        var position: SIMD3<Float> { sum / Float(count) }
        var color: SIMD3<Float> { colorSum / Float(count) }
    }
    let voxelSize: Float
    private(set) var voxels: [SIMD3<Int32>: Voxel] = [:]

    init(voxelSize: Float = 0.01) { self.voxelSize = voxelSize }

    func clear() { voxels.removeAll() }
    var count: Int { voxels.count }

    private func key(_ p: SIMD3<Float>) -> SIMD3<Int32> {
        SIMD3<Int32>(Int32(floor(p.x / voxelSize)),
                     Int32(floor(p.y / voxelSize)),
                     Int32(floor(p.z / voxelSize)))
    }

    func add(point: SIMD3<Float>, color: SIMD3<Float>) {
        let k = key(point)
        var v = voxels[k] ?? Voxel()
        v.sum += point
        v.colorSum += color
        v.count += 1
        voxels[k] = v
    }

    func add(points: [SIMD3<Float>], colors: [SIMD3<Float>]) {
        for (p, c) in zip(points, colors) { add(point: p, color: c) }
    }

    /// 後処理: 観測回数の少ないボクセル（外れ値）と孤立ボクセルを除去
    func cleanup(minObservations: Int = 2, minNeighbors: Int = 3) {
        voxels = voxels.filter { $0.value.count >= minObservations }
        let keys = Set(voxels.keys)
        voxels = voxels.filter { k, _ in
            var neighbors = 0
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                if dx == 0 && dy == 0 && dz == 0 { continue }
                if keys.contains(k &+ SIMD3<Int32>(Int32(dx), Int32(dy), Int32(dz))) {
                    neighbors += 1
                }
            }}}
            return neighbors >= minNeighbors
        }
    }

    /// 平滑化: 近傍ボクセル平均へ少し寄せる（ラプラシアン）
    func smooth(iterations: Int = 2, lambda: Float = 0.3) {
        for _ in 0..<iterations {
            var newPositions: [SIMD3<Int32>: SIMD3<Float>] = [:]
            for (k, v) in voxels {
                var sum = SIMD3<Float>.zero
                var n: Float = 0
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                    let nk = k &+ SIMD3<Int32>(Int32(dx), Int32(dy), Int32(dz))
                    if let nv = voxels[nk] {
                        sum += nv.position
                        n += 1
                    }
                }}}
                if n > 0 {
                    let avg = sum / n
                    newPositions[k] = v.position + (avg - v.position) * lambda
                }
            }
            for (k, p) in newPositions {
                guard var v = voxels[k] else { continue }
                v.sum = p * Float(v.count)
                voxels[k] = v
            }
        }
    }

    var fusedPoints: [SIMD3<Float>] { voxels.values.map(\.position) }
    var fusedColors: [SIMD3<Float>] { voxels.values.map(\.color) }

    /// ボクセル表面メッシュ → OBJ文字列（露出面のみ四角形化）
    func exportOBJ() -> String {
        let keys = Set(voxels.keys)
        var vertices: [SIMD3<Float>] = []
        var faces: [(Int, Int, Int, Int)] = []
        var vertexIndex: [SIMD3<Float>: Int] = [:]
        func idx(_ p: SIMD3<Float>) -> Int {
            if let i = vertexIndex[p] { return i }
            vertices.append(p)
            vertexIndex[p] = vertices.count
            return vertices.count
        }
        let s = voxelSize
        let dirs: [(SIMD3<Int32>, [SIMD3<Float>])] = [
            (SIMD3(1, 0, 0),  [SIMD3(1,0,0), SIMD3(1,1,0), SIMD3(1,1,1), SIMD3(1,0,1)]),
            (SIMD3(-1, 0, 0), [SIMD3(0,0,1), SIMD3(0,1,1), SIMD3(0,1,0), SIMD3(0,0,0)]),
            (SIMD3(0, 1, 0),  [SIMD3(0,1,0), SIMD3(0,1,1), SIMD3(1,1,1), SIMD3(1,1,0)]),
            (SIMD3(0, -1, 0), [SIMD3(0,0,0), SIMD3(1,0,0), SIMD3(1,0,1), SIMD3(0,0,1)]),
            (SIMD3(0, 0, 1),  [SIMD3(0,0,1), SIMD3(1,0,1), SIMD3(1,1,1), SIMD3(0,1,1)]),
            (SIMD3(0, 0, -1), [SIMD3(1,0,0), SIMD3(0,0,0), SIMD3(0,1,0), SIMD3(1,1,0)]),
        ]
        for k in keys {
            let origin = SIMD3<Float>(Float(k.x), Float(k.y), Float(k.z)) * s
            for (dir, corners) in dirs {
                if keys.contains(k &+ dir) { continue }
                let ids = corners.map { idx(origin + $0 * s) }
                faces.append((ids[0], ids[1], ids[2], ids[3]))
            }
        }
        var out = "# DepthPro2 scan mesh\n"
        for v in vertices {
            out += String(format: "v %.4f %.4f %.4f\n", v.x, v.y, v.z)
        }
        for f in faces {
            out += "f \(f.0) \(f.1) \(f.2) \(f.3)\n"
        }
        return out
    }
}

extension VoxelFusion {
    /// バイナリSTL（3Dプリンタ用）。四角形面を2三角形に分割。
    func exportSTL() -> Data {
        let keys = Set(voxels.keys)
        let s = voxelSize
        let dirs: [(SIMD3<Int32>, [SIMD3<Float>])] = [
            (SIMD3(1, 0, 0),  [SIMD3(1,0,0), SIMD3(1,1,0), SIMD3(1,1,1), SIMD3(1,0,1)]),
            (SIMD3(-1, 0, 0), [SIMD3(0,0,1), SIMD3(0,1,1), SIMD3(0,1,0), SIMD3(0,0,0)]),
            (SIMD3(0, 1, 0),  [SIMD3(0,1,0), SIMD3(0,1,1), SIMD3(1,1,1), SIMD3(1,1,0)]),
            (SIMD3(0, -1, 0), [SIMD3(0,0,0), SIMD3(1,0,0), SIMD3(1,0,1), SIMD3(0,0,1)]),
            (SIMD3(0, 0, 1),  [SIMD3(0,0,1), SIMD3(1,0,1), SIMD3(1,1,1), SIMD3(0,1,1)]),
            (SIMD3(0, 0, -1), [SIMD3(1,0,0), SIMD3(0,0,0), SIMD3(0,1,0), SIMD3(1,1,0)]),
        ]
        var triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        for k in keys {
            let origin = SIMD3<Float>(Float(k.x), Float(k.y), Float(k.z)) * s
            for (dir, corners) in dirs {
                if keys.contains(k &+ dir) { continue }
                let v = corners.map { origin + $0 * s }
                triangles.append((v[0], v[1], v[2]))
                triangles.append((v[0], v[2], v[3]))
            }
        }
        var data = Data(count: 80)
        var count = UInt32(triangles.count)
        data.append(Data(bytes: &count, count: 4))
        for (a, b, c) in triangles {
            let n = simd_normalize(simd_cross(b - a, c - a))
            for v in [n, a, b, c] {
                var x = v.x, y = v.y, z = v.z
                data.append(Data(bytes: &x, count: 4))
                data.append(Data(bytes: &y, count: 4))
                data.append(Data(bytes: &z, count: 4))
            }
            var attr: UInt16 = 0
            data.append(Data(bytes: &attr, count: 2))
        }
        return data
    }
}
