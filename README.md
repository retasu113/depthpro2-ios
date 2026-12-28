# DepthPro2 iOS

Apple Depth Pro 2（公式Core ML版）をオンデバイス実行し、ライブカメラ・写真・動画からメートル単位の深度を推定するiPhoneアプリ。研究・学習・非商用プロトタイプ用。

## セットアップ
1. Hugging Face `apple/DepthPro2-coreml` から `depthpro2-s_w4.mlpackage`（約51MB）をダウンロード
2. `DepthPro2/` フォルダに配置（Xcodeが `.mlmodelc` にコンパイル）
3. XcodeGen でプロジェクト生成: `xcodegen generate`
4. Xcode 16以降で開き、iOS 18以降の実機で実行

任意: `depthpro2-b_w4.mlpackage`（約188MB）を置くと設定画面で切替可能。
メモリ不足時は Signing & Capabilities で Increased Memory Limit を追加。

## 仕様
- 入力 `frame` Float16 (1,3,H,W) RGB[0,1] / 出力 `inverse_depth` (1,H,W)
- `depth_m = f_px / (W * inverse_depth)`（Z距離）
- 解像度 640x360 / 854x480、ステートフル推論（MLState）
- カメラ内部パラメータから fx 取得、写真はEXIF 35mm換算、無ければ推定値と明示

## ライセンス
モデル重みは Apple Machine Learning Research Model License（非商用研究・学術用途限定）。本リポジトリにモデルは含まれない。
