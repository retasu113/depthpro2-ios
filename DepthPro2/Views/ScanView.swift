import SwiftUI
import ARKit
import SceneKit

struct ScanView: View {
    @Environment(AppState.self) private var state
    @State private var scan = ScanEngine()
    @State private var showPreview = false
    @State private var shareURL: URL?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack {
                ARViewContainer(session: scan.session)
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                Text(scan.status)
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button(scan.isScanning ? "スキャン停止" : "スキャン開始") { toggle() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!state.modelLoaded)
                    Button("クリア") { scan.clear() }
                        .buttonStyle(.bordered)
                    Button("3Dプレビュー") { showPreview = true }
                        .buttonStyle(.bordered)
                        .disabled(scan.pointCount == 0)
                    Button("PLY書き出し") { shareURL = scan.exportPLY() }
                        .buttonStyle(.bordered)
                        .disabled(scan.pointCount == 0)
                    Button("OBJメッシュ") { shareURL = scan.exportOBJ() }
                        .buttonStyle(.bordered)
                        .disabled(scan.pointCount == 0)
                    Button("STL") { shareURL = scan.exportSTL() }
                        .buttonStyle(.bordered)
                        .disabled(scan.pointCount == 0)
                    Button("USDZ") { shareURL = scan.exportUSDZ() }
                        .buttonStyle(.bordered)
                        .disabled(scan.pointCount == 0)
                }
                .padding(.vertical, 8)
                Text("LiDAR不要。ARKitのカメラ姿勢とDepth Pro 2の深度を融合して点群を作ります。ゆっくり動かしながら対象を一周してください。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal)
                Spacer()
            }
            .navigationTitle("3Dスキャン")
            .sheet(isPresented: $showPreview) {
                PointCloudPreview(geometry: scan.makeGeometry())
            }
            .sheet(item: $shareURL) { url in
                ShareSheet(items: [url])
            }
            .onDisappear { if scan.isScanning { scan.stop() } }
        }
    }

    private func toggle() {
        if scan.isScanning {
            scan.stop()
            return
        }
        Task { await state.engine.resetState() }
        scan.onFrame = { [weak state] rawPb, fx, w, transform, intrinsics in
            nonisolated(unsafe) let pb = rawPb
            Task { @MainActor in
                guard let state, !busy else { return }
                busy = true
                defer { busy = false }
                let scale = Double(state.resolution.width) / Double(w)
                if let (map, _) = try? await state.engine.predict(
                    pixelBuffer: pb, focalPx: fx * scale) {
                    scan.integrate(depth: map, cameraTransform: transform,
                                   intrinsics: intrinsics, imageWidth: w,
                                   colorBuffer: pb)
                    state.currentDepth = map
                    state.rerender()
                }
            }
        }
        scan.start()
    }
}

struct ARViewContainer: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.automaticallyUpdatesLighting = true
        return view
    }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct PointCloudPreview: View {
    let geometry: SCNGeometry?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SceneView(scene: makeScene(), options: [.allowsCameraControl, .autoenablesDefaultLighting])
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("点群プレビュー")
                .toolbar {
                    Button("閉じる") { dismiss() }
                }
        }
    }
    private func makeScene() -> SCNScene {
        let scene = SCNScene()
        if let geometry {
            let node = SCNNode(geometry: geometry)
            scene.rootNode.addChildNode(node)
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.position = SCNVector3(0, 0, 3)
        scene.rootNode.addChildNode(camera)
        return scene
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
