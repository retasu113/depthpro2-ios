import Foundation
import CoreML
import Observation

/// Hugging Faceの .mlpackage（フォルダ）をファイル単位で取得し、コンパイルして保存する
@MainActor
@Observable
final class ModelDownloader {
    var isDownloading = false
    var status = ""

    nonisolated static let repo = "apple/DepthPro2-coreml"
    nonisolated static let revision = "4e607a682f993bbf95035054fc78ba9ffc81faf2"

    nonisolated static func installedURL(_ name: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "\(name).mlmodelc")
    }

    private struct Entry: Decodable { let type: String; let path: String; let size: Int64 }

    private static func check(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    }

    func download(_ name: String) async -> Bool {
        guard !isDownloading else { return false }
        isDownloading = true
        defer { isDownloading = false }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        do {
            status = "ファイル一覧を取得中…"
            let package = "\(name).mlpackage"
            let list = URL(string: "https://huggingface.co/api/models/\(Self.repo)/tree/\(Self.revision)/\(package)?recursive=true")!
            let (data, response) = try await URLSession.shared.data(from: list)
            try Self.check(response)
            let files = try JSONDecoder().decode([Entry].self, from: data).filter { $0.type == "file" }
            guard !files.isEmpty else { throw URLError(.fileDoesNotExist) }
            for (index, file) in files.enumerated() {
                status = "ダウンロード中 \(index + 1)/\(files.count)（\(file.size / 1_000_000) MB）"
                let remote = URL(string: "https://huggingface.co/\(Self.repo)/resolve/\(Self.revision)/\(file.path)")!
                let (temp, result) = try await URLSession.shared.download(from: remote)
                try Self.check(result)
                let size = try fm.attributesOfItem(atPath: temp.path)[.size] as? Int64
                guard size == file.size else { throw URLError(.cannotDecodeContentData) }
                let dest = staging.appending(path: file.path)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: temp, to: dest)
            }
            status = "コンパイル中…"
            let compiled = try await MLModel.compileModel(at: staging.appending(path: package))
            let target = Self.installedURL(name)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: compiled, to: target)
            status = "インストール完了"
            return true
        } catch {
            status = "失敗: \(error.localizedDescription)"
            return false
        }
    }
}
