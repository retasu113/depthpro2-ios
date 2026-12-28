import SwiftUI
import PhotosUI
import AVFoundation

struct ImportView: View {
    @Environment(AppState.self) private var state
    @State private var item: PhotosPickerItem?
    @State private var status: String?
    @State private var processing = false

    var body: some View {
        NavigationStack {
            VStack {
                DepthDisplayView()
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                ControlsView()
                PhotosPicker(selection: $item, matching: .any(of: [.images, .videos])) {
                    Label("写真・動画を選択", systemImage: "photo.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(processing || !state.modelLoaded)
                if processing { ProgressView() }
                if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal)
                }
                Spacer()
            }
            .navigationTitle("写真・動画")
            .onChange(of: item) { _, new in
                guard let new else { return }
                Task { await process(new) }
            }
        }
    }

    private func process(_ item: PhotosPickerItem) async {
        processing = true
        defer { processing = false }
        await state.engine.resetState()
        // 動画判定
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try? await item.loadTransferable(type: MovieFile.self) else {
                status = "動画の読み込みに失敗しました"
                return
            }
            status = "動画を処理中…（f_pxは推定値）"
            do {
                try await MediaProcessor.processVideo(
                    url: movie.url, engine: state.engine, resolution: state.resolution
                ) { img, map, _ in
                    Task { @MainActor in
                        state.depthImage = img
                        state.currentDepth = map
                    }
                }
                status = "動画処理完了（f_pxは推定値のため距離は目安）"
            } catch {
                status = "動画処理失敗: \(error.localizedDescription)"
            }
            return
        }
        // 写真
        guard let data = try? await item.loadTransferable(type: Data.self),
              let ui = UIImage(data: data) else {
            status = "写真の読み込みに失敗しました"
            return
        }
        let w = state.resolution.width, h = state.resolution.height
        guard let pb = MediaProcessor.pixelBuffer(from: ui, width: w, height: h) else {
            status = "画像変換に失敗しました"
            return
        }
        let exifF = MediaProcessor.focalPx(fromPhotoData: data, inputWidth: w)
        let fPx = exifF ?? Double(w) * 0.71
        do {
            let (map, ms) = try await state.engine.predict(pixelBuffer: pb, focalPx: fPx)
            state.currentDepth = map
            state.sourceImage = ui.cgImage
            state.stats.milliseconds = ms
            state.rerender()
            status = exifF != nil
                ? "EXIF焦点距離を使用（f_px=\(Int(fPx))）"
                : "EXIFが無いためf_pxは推定値です（距離は目安）"
        } catch {
            status = "推論失敗: \(error.localizedDescription)"
        }
    }
}

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}
