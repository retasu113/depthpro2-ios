import SwiftUI
import AVFoundation
import PhotosUI
import Photos

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var downloader = ModelDownloader()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            LiveView()
                .tabItem { Label("ライブ", systemImage: "camera") }
                .tag(0)
            ImportView()
                .tabItem { Label("写真・動画", systemImage: "photo.on.rectangle") }
                .tag(1)
            ScanView()
                .tabItem { Label("3Dスキャン", systemImage: "cube.transparent") }
                .tag(3)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
                .tag(2)
        }
        .task { await state.loadModel() }
        .alert("メモリ警告", isPresented: Binding(
            get: { state.memoryWarning },
            set: { state.memoryWarning = $0 })) {
            Button("640×360に下げる") {
                state.resolution = .r640x360
                state.memoryWarning = false
                Task { await state.reloadForSettingsChange() }
            }
            Button("閉じる", role: .cancel) { state.memoryWarning = false }
        } message: {
            Text("メモリが逼迫しています。解像度を下げると安定します。")
        }
    }
}

struct ModelMissingView: View {
    let message: String
    var body: some View {
        ContentUnavailableView {
            Label("モデルが未配置です", systemImage: "cube.box")
        } description: {
            Text("""
            \(message)

            Hugging Face の apple/DepthPro2-coreml から \
            depthpro2-s_w4.mlpackage（約51MB）をダウンロードし、\
            Xcodeプロジェクトに追加して再ビルドしてください。
            """)
        }
    }
}

struct DepthDisplayView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let depth = state.depthImage {
                    switch state.displayMode {
                    case .color, .grayscale:
                        Image(decorative: depth, scale: 1)
                            .resizable().scaledToFit()
                    case .blend:
                        if let src = state.sourceImage {
                            Image(decorative: src, scale: 1).resizable().scaledToFit()
                        }
                        Image(decorative: depth, scale: 1)
                            .resizable().scaledToFit()
                            .opacity(state.blendAlpha)
                    case .split:
                        if let src = state.sourceImage {
                            Image(decorative: src, scale: 1).resizable().scaledToFit()
                        }
                        Image(decorative: depth, scale: 1)
                            .resizable().scaledToFit()
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: geo.size.width * state.splitPosition)
                            }
                    }
                } else if let err = state.modelError, !state.modelLoaded {
                    ModelMissingView(message: err)
                } else {
                    ProgressView("モデル読み込み中…")
                        .foregroundStyle(.white)
                }
                if let d = state.tappedDepth, let p = state.tapPoint {
                    Text(String(format: "%.2f m", d))
                        .font(.headline.monospacedDigit())
                        .padding(6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .position(x: p.x, y: max(p.y - 30, 20))
                }
                if state.showHUD, state.modelLoaded {
                    VStack {
                        HStack {
                            Text(String(format: "%.0f ms / %.1f fps / %.0f MB",
                                        state.stats.milliseconds, state.stats.fps,
                                        state.stats.memoryMB))
                                .font(.caption.monospacedDigit())
                                .padding(6)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(8)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let nx = location.x / geo.size.width
                let ny = location.y / geo.size.height
                state.tapPoint = location
                state.tappedDepth = state.currentDepth?.depth(atNormalizedX: nx, y: ny)
            }
        }
    }
}

struct ControlsView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        @Bindable var state = state
        VStack(spacing: 8) {
            Picker("表示", selection: $state.displayMode) {
                ForEach(DisplayMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: state.displayMode) { state.rerender() }
            if state.displayMode == .blend {
                HStack { Text("ブレンド"); Slider(value: $state.blendAlpha, in: 0...1) }
            }
            if state.displayMode == .split {
                HStack { Text("分割位置"); Slider(value: $state.splitPosition, in: 0...1) }
            }
            HStack {
                Text("近 \(state.rangeMin, specifier: "%.1f")m")
                Slider(value: $state.rangeMin, in: 0.1...5)
                    .onChange(of: state.rangeMin) { state.rerender() }
            }
            HStack {
                Text("遠 \(state.rangeMax, specifier: "%.0f")m")
                Slider(value: $state.rangeMax, in: 2...50)
                    .onChange(of: state.rangeMax) { state.rerender() }
            }
        }
        .padding(.horizontal)
    }
}
