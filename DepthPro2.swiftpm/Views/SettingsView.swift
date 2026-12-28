import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("モデル") {
                    Picker("モデル", selection: $state.modelName) {
                        Text("S (51MB)").tag("depthpro2-s_w4")
                        Text("B (188MB)").tag("depthpro2-b_w4")
                    }
                    Picker("解像度", selection: $state.resolution) {
                        ForEach(ModelResolution.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Compute Units", selection: $state.compute) {
                        ForEach(ComputeChoice.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: state.resolution) { Task { await state.reloadForSettingsChange() } }
                    Button("設定を反映して再読み込み") {
                        Task { await state.reloadForSettingsChange() }
                    }
                    LabeledContent("状態", value: state.modelLoaded ? "読み込み済み" : "未読み込み")
                    if let err = state.modelError {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section("表示") {
                    Toggle("パフォーマンスHUD", isOn: $state.showHUD)
                }
                Section("ライセンス") {
                    Text("Depth Pro 2 の重みは Apple Machine Learning Research Model License により、非商用の研究・学術開発用途に限定されます。")
                        .font(.footnote)
                }
            }
            .navigationTitle("設定")
        }
    }
}
