import Foundation
import simd

/// TSDFボリューム + Marching Cubes メッシュ生成
/// ボクセル融合より滑らかな表面を作る（Scaniverse方式の中核）
final class TSDFVolume {
    struct Cell {
        var tsdf: Float = 0
        var weight: Float = 0
        var color: SIMD3<Float> = .zero
        var colorWeight: Float = 0
    }
    let voxelSize: Float
    let truncation: Float
    private(set) var cells: [SIMD3<Int32>: Cell] = [:]

    init(voxelSize: Float = 0.008) {
        self.voxelSize = voxelSize
        self.truncation = voxelSize * 4
    }

    func clear() { cells.removeAll() }
    var count: Int { cells.count }

    private func key(_ p: SIMD3<Float>) -> SIMD3<Int32> {
        SIMD3<Int32>(Int32(floor(p.x / voxelSize)),
                     Int32(floor(p.y / voxelSize)),
                     Int32(floor(p.z / voxelSize)))
    }
    private func center(_ k: SIMD3<Int32>) -> SIMD3<Float> {
        (SIMD3<Float>(Float(k.x), Float(k.y), Float(k.z)) + 0.5) * voxelSize
    }

    /// 深度観測をTSDFへ統合。cameraPos から point へのレイ沿いに更新。
    func integrate(point: SIMD3<Float>, color: SIMD3<Float>, cameraPos: SIMD3<Float>) {
        let dir = point - cameraPos
        let dist = simd_length(dir)
        guard dist > 0.1 else { return }
        let ray = dir / dist
        // 表面の前後 truncation 範囲のボクセルを更新
        let steps = Int(truncation / voxelSize) + 1
        for i in -steps...steps {
            let p = point + ray * (Float(i) * voxelSize)
            let k = key(p)
            let c = center(k)
            // 符号付き距離: 表面より手前が正、奥が負
            let sdf = dist - simd_length(c - cameraPos)
            guard abs(sdf) <= truncation else { continue }
            let tsdf = max(-1, min(1, sdf / truncation))
            var cell = cells[k] ?? Cell()
            let w: Float = 1
            let newWeight = cell.weight + w
            cell.tsdf = (cell.tsdf * cell.weight + tsdf * w) / newWeight
            if abs(sdf) < voxelSize * 1.5 {
                cell.color = (cell.color * cell.colorWeight + color * w) / (cell.colorWeight + w)
                cell.colorWeight = min(cell.colorWeight + w, 32)
            }
            cell.weight = min(newWeight, 32)
            cells[k] = cell
        }
    }

    /// 観測不足セル除去
    func cleanup(minWeight: Float = 2) {
        cells = cells.filter { $0.value.weight >= minWeight }
    }

    var surfacePoints: [SIMD3<Float>] {
        cells.compactMap { k, c in
            abs(c.tsdf) < 0.5 ? center(k) : nil
        }
    }
    var surfaceColors: [SIMD3<Float>] {
        cells.compactMap { _, c in
            abs(c.tsdf) < 0.5 ? c.color : nil
        }
    }

    /// Surface Nets メッシュ生成（Marching Cubes代替、滑らかな表面）
    func marchingCubes() -> (vertices: [SIMD3<Float>], normals: [SIMD3<Float>],
                             colors: [SIMD3<Float>], indices: [UInt32]) {
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var colors: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        guard !cells.isEmpty else { return (vertices, normals, colors, indices) }
        let cornerOffsets: [SIMD3<Int32>] = [
            SIMD3(0,0,0), SIMD3(1,0,0), SIMD3(1,1,0), SIMD3(0,1,0),
            SIMD3(0,0,1), SIMD3(1,0,1), SIMD3(1,1,1), SIMD3(0,1,1),
        ]
        let edges: [(Int, Int)] = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),
                                   (0,4),(1,5),(2,6),(3,7)]
        func value(_ k: SIMD3<Int32>) -> Float? { cells[k]?.tsdf }
        func gradient(_ k: SIMD3<Int32>) -> SIMD3<Float> {
            let dx = (value(k &+ SIMD3(1,0,0)) ?? 0) - (value(k &- SIMD3(1,0,0)) ?? 0)
            let dy = (value(k &+ SIMD3(0,1,0)) ?? 0) - (value(k &- SIMD3(0,1,0)) ?? 0)
            let dz = (value(k &+ SIMD3(0,0,1)) ?? 0) - (value(k &- SIMD3(0,0,1)) ?? 0)
            let g = SIMD3<Float>(dx, dy, dz)
            let l = simd_length(g)
            return l > 0 ? g / l : SIMD3(0, 1, 0)
        }
        // 符号変化のあるキューブごとに頂点を1つ置く
        var cubeVertex: [SIMD3<Int32>: UInt32] = [:]
        var cubes = Set<SIMD3<Int32>>()
        for k in cells.keys {
            for dx in -1...0 { for dy in -1...0 { for dz in -1...0 {
                cubes.insert(k &+ SIMD3<Int32>(Int32(dx), Int32(dy), Int32(dz)))
            }}}
        }
        for cube in cubes {
            var vals: [Float] = []
            var valid = true
            for off in cornerOffsets {
                if let v = value(cube &+ off) { vals.append(v) }
                else { valid = false; break }
            }
            guard valid else { continue }
            var crossings: [SIMD3<Float>] = []
            for (a, b) in edges {
                let va = vals[a], vb = vals[b]
                guard (va < 0) != (vb < 0) else { continue }
                let t = abs(va - vb) > 1e-6 ? va / (va - vb) : 0.5
                let pa = center(cube &+ cornerOffsets[a])
                let pb = center(cube &+ cornerOffsets[b])
                crossings.append(pa + (pb - pa) * t)
            }
            guard !crossings.isEmpty else { continue }
            let avg = crossings.reduce(SIMD3<Float>.zero, +) / Float(crossings.count)
            cubeVertex[cube] = UInt32(vertices.count)
            vertices.append(avg)
            normals.append(gradient(cube))
            colors.append(cells[cube]?.color ?? .zero)
        }
        // 符号変化する辺を共有する4キューブを四角形で結ぶ
        let axisDirs: [SIMD3<Int32>] = [SIMD3(1,0,0), SIMD3(0,1,0), SIMD3(0,0,1)]
        for k in cells.keys {
            guard let v0 = value(k) else { continue }
            for axis in 0..<3 {
                let nk = k &+ axisDirs[axis]
                guard let v1 = value(nk), (v0 < 0) != (v1 < 0) else { continue }
                // 辺の周りの4キューブ
                let others = [(axis + 1) % 3, (axis + 2) % 3] // 巡回順で面の向きを揃える
                func offset(_ a: Int32, _ b: Int32) -> SIMD3<Int32> {
                    var o = SIMD3<Int32>(0, 0, 0)
                    o[others[0]] = a
                    o[others[1]] = b
                    return k &+ o
                }
                let quad = [offset(0, 0), offset(-1, 0), offset(-1, -1), offset(0, -1)]
                let ids = quad.compactMap { cubeVertex[$0] }
                guard ids.count == 4 else { continue }
                if v0 < 0 {
                    indices.append(contentsOf: [ids[0], ids[1], ids[2], ids[0], ids[2], ids[3]])
                } else {
                    indices.append(contentsOf: [ids[0], ids[2], ids[1], ids[0], ids[3], ids[2]])
                }
            }
        }
        return (vertices, normals, colors, indices)
    }
}
