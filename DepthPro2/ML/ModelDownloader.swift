import Foundation
import Compression

/// アプリ内からDepth Pro 2モデルをダウンロードしてDocumentsに保存する
@MainActor
@Observable
final class ModelDownloader {
    var progress: Double = 0
    var isDownloading = false
    var status = ""
    var isInstalled = false

    static let modelURL = URL(string:
        "https://huggingface.co/apple/DepthPro2-coreml/resolve/main/depthpro2-s_w4.mlpackage.zip")!

    static var documentsModelURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("depthpro2-s_w4.mlpackage")
    }

    init() {
        isInstalled = FileManager.default.fileExists(atPath: Self.documentsModelURL.path)
    }

    func download() async {
        guard !isDownloading else { return }
        isDownloading = true
        progress = 0
        status = "ダウンロード中…"
        defer { isDownloading = false }
        do {
            let (tempURL, _) = try await URLSession.shared.download(from: Self.modelURL)
            status = "展開中…"
            let dest = Self.documentsModelURL
            try? FileManager.default.removeItem(at: dest)
            try ZipExtractor.extract(zipAt: tempURL,
                                     to: dest.deletingLastPathComponent())
            isInstalled = FileManager.default.fileExists(atPath: dest.path)
            status = isInstalled ? "インストール完了" : "展開に失敗しました"
            progress = 1
        } catch {
            status = "失敗: \(error.localizedDescription)"
        }
    }
}

/// 最小ZIP展開（stored / deflate対応）
enum ZipExtractor {
    static func extract(zipAt url: URL, to directory: URL) throws {
        let data = try Data(contentsOf: url)
        var offset = 0
        while offset + 30 <= data.count {
            let sig = data[offset..<offset + 4]
            guard sig == Data([0x50, 0x4B, 0x03, 0x04]) else { break }
            func u16(_ o: Int) -> Int {
                Int(data[offset + o]) | Int(data[offset + o + 1]) << 8
            }
            func u32(_ o: Int) -> Int {
                Int(data[offset + o]) | Int(data[offset + o + 1]) << 8
                    | Int(data[offset + o + 2]) << 16 | Int(data[offset + o + 3]) << 24
            }
            let method = u16(8)
            let compSize = u32(18)
            let nameLen = u16(26)
            let extraLen = u16(28)
            let nameStart = offset + 30
            let name = String(bytes: data[nameStart..<nameStart + nameLen],
                              encoding: .utf8) ?? ""
            let contentStart = nameStart + nameLen + extraLen
            let content = data[contentStart..<contentStart + compSize]
            offset = contentStart + compSize
            guard !name.isEmpty, !name.hasSuffix("/") else { continue }
            let outURL = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: outURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            switch method {
            case 0:
                try content.write(to: outURL)
            case 8:
                let inflated = try inflate(Data(content), expectedSize: u32(22))
                try inflated.write(to: outURL)
            default:
                throw DepthError.modelLoadFailed("未対応の圧縮方式: \(method)")
            }
        }
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self), expectedSize,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else {
            throw DepthError.modelLoadFailed("展開に失敗")
        }
        return output
    }
}
