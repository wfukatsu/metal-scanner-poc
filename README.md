# metal-scanner-poc (v2.0)

iPhone 17 の背面カメラ・フラッシュ・内蔵センサーを活用し、金属材料の**材質識別**・**残量計測**・**端材再利用判定**を非破壊・非接触で一次推定する iOS ネイティブ PoC リポジトリです。

> **重要な制約・免責事項**  
> 本 PoC は一次推定と再利用候補の提示を目的としています。材料証明、化学組成・合金規格の確定、取引用の計量、製造品質保証、安全上重要な判断、自動加工指示には使用しないでください。

## 構成

```text
metal-scanner-poc/
├── docs/
│   ├── user-guide.md            # アプリ使い方ガイド（画面スクリーンショット付き）
│   ├── images/                  # 使い方ガイド用 UI スクリーンショット
│   ├── requirements.md          # 要件定義書 v2.0
│   └── experiment-protocol.md   # 実験・校正・受入テスト手順書（AT-01〜AT-19）
├── ios/
│   ├── MetalScannerCore/        # プラットフォーム非依存のコア Swift Package
│   │   ├── Models.swift, ModeAndWorkflowModels.swift, MeasurementModels.swift
│   │   ├── MaterialMaster.swift             # 材料マスター（密度・形鋼単位重量・OCRパーサー）
│   │   ├── GeometryAndHomography.swift      # 2D多角形幾何・3×3平面ホモグラフィ透視補正
│   │   ├── PlateSegmentationAndQuality.swift # 鋼板外周/穴抽出・基準マーカー検出・撮影品質診断・端面候補検出
│   │   ├── QuantityCalculator.swift         # SI単位系の残量・重量・残存率計算エンジン（鋼板/形鋼/パイプ/丸棒/コイル/スクラップ）
│   │   ├── CADAndCSVExporter.swift          # SVG/DXF（mm単位）入出力・検証・CSV出力
│   │   ├── ReuseAssessmentEngine.swift      # P2 端材再利用適合判定・2D配置ネスティング
│   │   └── LocalRuleClassifier / FeatureExtractor / ExternalAIClient / ScanSessionController / Tests
│   └── MetalScannerApp/         # iPhone 17 / SwiftUI アプリ（3モード切替・輪郭手動補正・Vision OCR・履歴・学習モード・XcodeGen project.yml）
├── server/                      # 外部マルチモーダルAI用 FastAPI ゲートウェイ（OpenAI Structured Outputs、認証、サイズ・レート制限）
├── tools/
│   ├── evaluate_scans.py        # 材質識別 JSON 検証・方式別評価レポート & CSV 出力（v1.0/v2.0互換）
│   └── evaluate_measurements.py # 残量計測 JSON 検証・誤差中央値/p95・計測不能率レポート & CSV 出力
└── .github/workflows/ci.yml     # GitHub Actions CI（Swiftテスト・iOSビルド・Pythonテスト）
```

## 実装済み機能（v2.0）

- **共通機能・3モード切替 (`COM-01`〜`COM-09`)**
  - ホーム上部の3モード切替 UI（`材質識別` / `残量計測` / `再利用判定`）とモード固有 UI 表示
  - 未保存変更の破棄確認ダイアログ、モード切替・再撮影時の外部 AI 送信同意自動リセット
  - 確認済み材質の残量計測モードへの明示的引継ぎ（元 `scan_id` を `InputEvidence` として保持）
  - 端末内永続履歴ストア・JSON エクスポート（v1.0 後方互換）・CSV 出力・既存写真読込
- **材質識別モード（Phase 1 / P0, `FR-01`〜`FR-18`）**
  - 通常光→フラッシュ連続撮影、露出/WB/フォーカス固定・制約記録、RGB/彩度/輝度/白飛び/画像差・磁場差抽出
  - オフラインのルール推定＋オンデバイス Core ML (NPU) 学習・推論＋オプトイン外部マルチモーダル AI 比較
- **残量計測モード（Phase 2〜4 / P0〜P1, `QTY-01`〜`QTY-15`）**
  - **P0 鋼板・端材**: 同一平面の基準マーカー4隅による 3×3 透視変換（ホモグラフィ）、外周・内部穴の抽出、画像上への重畳表示とドラッグ手動補正、撮影品質診断（ぼけ・過露出・反射・はみ出し・マーカー欠損）
  - **SI 単位計算・未算出保証**: 内部 SI 単位（m, m², m³, kg, kg/m³）正規化。基準寸法・板厚・密度が欠落する場合は確定重量を非表示（`AT-12`）。`2.05 m² × 10 mm × 7,850 kg/m³ = 160.925 kg`（表示 `160.9 kg`）・元面積 `3.0 m²` で残存率 `68.3%`（`AT-13`）
  - **P1 形状拡張**: H形鋼・形鋼（JIS規格単位重量）、パイプ（外径・内径/肉厚・端面本数候補＋隠れ本数確認）、丸棒、金属コイル（巻芯除外・充填率・展開長）、P2 金属スクラップ範囲推定
  - **P1 ラベル OCR & CAD 出力**: Vision OCR による規格・板厚・材料番号候補抽出（利用者確認後に採用）、mm 単位の SVG・DXF エクスポート（外周・穴レイヤー分離）
  - **LiDAR 非対応フォールバック**: 通常版 iPhone 17 でも基準マーカー方式で完全動作
- **再利用判定モード（Phase 5 / P2, `REU-01`〜`REU-07`）**
  - 保存済み端材のみを対象としサンプル数値を非表示。DXF / SVG 2D 閉輪郭の厳格検証・読込（スクリプト要素拒否）
  - 材質・板厚適合判定、外周内・穴回避・非重複・切断幅（カーフ）・余白・安全余裕・回転制限を満たす配置候補探索と可視化
  - 在庫管理向けの冪等・楽観的ロック・追記履歴モデル（`IdempotentInventoryLedger` / `AT-19`）

## クイックスタート

### 1. コア Swift パッケージの単体テスト（macOS）

```bash
swift test --package-path ios/MetalScannerCore
```

### 2. iOS アプリのプロジェクト生成・ビルド（Xcode + XcodeGen）

```bash
brew install xcodegen
cd ios/MetalScannerApp
xcodegen generate
open MetalScannerApp.xcodeproj
```

### 3. FastAPI 外部 AI ゲートウェイ

```bash
cd server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
uvicorn app.main:app --host 127.0.0.1 --port 8000
```

### 4. Python テストおよび評価レポート生成

```bash
python3 -m unittest discover -s server/tests -v
python3 -m unittest discover -s tools/tests -v

# 材質識別レポート・CSV
python3 tools/evaluate_scans.py path/to/identify_json_dir --output report_identify.md --csv identify.csv

# 残量計測レポート・CSV (AT-14)
python3 tools/evaluate_measurements.py path/to/measure_json_dir --output report_measure.md --csv measure.csv
```
