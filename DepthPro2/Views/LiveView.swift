import SwiftUI
import AVFoundation
import Photos

struct LiveView: View {
    @Environment(AppState.self) private var state
    @State private var permissionDenied = false
    @State private var running = false
    @State private var savedMessage: String?

    var body: some View {
        NavigationStack {
            VStack {
                DepthDisplayView()
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                ControlsView()
                HStack {
                    Button(running ? "停止" : "カメラ開始") {
                        Task { await toggle() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("深度PNGを保存") { savePNG() }
                        .buttonStyle(.bordered)
                        .disabled(state.depthImage == nil)
                }
                .padding(.vertical, 8)
                if let savedMessage {
                    Text(savedMessage).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .navigationTitle("Depth Pro 2")
            .alert("カメラ権限がありません", isPresented: $permissionDenied) {
                Button("設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("閉じる", role: .cancel) {}
            } message: {
                Text("設定アプリでカメラへのアクセスを許可してください。")
            }
            .onDisappear {
                state.camera.stop()
                running = false
            }
        }
    }

    private func toggle() async {
        if running {
            state.camera.stop()
            running = false
            return
        }
        guard await state.camera.requestPermission() else {
            permissionDenied = true
            return
        }
        do {
            try state.camera.configure()
        } catch {
            savedMessage = "カメラ初期化失敗: \(error.localizedDescription)"
            return
        }
        await state.engine.resetState()
        state.camera.onFrame = { [weak state] rawPb, fx, w in
            nonisolated(unsafe) let pb = rawPb
            Task { @MainActor in state?.processLiveFrame(pb, fx: fx, frameWidth: w) }
        }
        state.camera.start()
        running = true
    }

    private func savePNG() {
        guard let img = state.depthImage, let data = DepthRenderer.pngData(img) else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in savedMessage = "写真ライブラリへの保存が許可されていません" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { ok, err in
                Task { @MainActor in
                    savedMessage = ok ? "保存しました" : "保存失敗: \(err?.localizedDescription ?? "")"
                }
            }
        }
    }
}
