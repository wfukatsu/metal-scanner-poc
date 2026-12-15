# metal-scanner-poc

iPhone 17 の背面カメラ・フラッシュ・内蔵磁気センサーを用いた非破壊・非接触の金属材質一次推定 PoC リポジトリです。端末内のルールベース推定と外部マルチモーダル AI 推定を同一スキャン上で比較し、正解ラベル付きの JSON データセットを収集・評価します。

> **重要な制約・免責事項**  
> 本 PoC は材質の一次推定を目的としています。化学組成の特定、合金規格の確定、材料証明、製造品質保証、安全上重要な判断には使用しないでください。

## 構成

```text
metal-scanner-poc/
├── docs/
│   ├── requirements.md          # 要件定義書 v1.0
│   └── experiment-protocol.md   # 実験・受入テスト手順書
├── ios/
│   ├── MetalScannerCore/        # プラットフォーム非依存のコア Swift Package（モデル・特徴抽出・ローカル分類・APIクライアント・JSON出力・単体テスト）
│   └── MetalScannerApp/         # iPhone 17 / SwiftUI アプリ（AVFoundation・Core Motion・Keychain・UI・XcodeGen project.yml）
├── server/                      # 外部マルチモーダルAI用 FastAPI ゲートウェイ（OpenAI Structured Outputs、認証、サイズ・レート制限）
├── tools/                       # エクスポート済み JSON 検証・方式別評価レポート生成ツール
└── .github/workflows/ci.yml     # GitHub Actions CI（Swiftテスト・iOSビルド・Pythonテスト）
```

## P0 実装済み機能

- **撮影・センサー (`FR-01`〜`FR-05`)**
  - 背面カメラのライブプレビューと中央 ROI 枠表示（権限拒否時は設定画面への案内）
  - 通常光→フラッシュありの連続撮影と中央 ROI クロップ
  - 可能な範囲での露出・ホワイトバランス・フォーカス固定および制約状態の記録・表示
  - ROI 画像の RGB 平均・彩度・輝度・白飛び率、およびフラッシュ有無の**画像輝度差・色差**の決定論的算出（物理反射率とは呼ばない）
  - Core Motion 磁気センサーの基準値と試料接近時の磁場差（取得不能時は `null`、磁場差単独で材質確定しない）
- **端末内ルール推定 (`FR-06`, `NFR-01`, `NFR-02`)**
  - 完全オフライン実行（推論時間計測付き）
  - 銅・真鍮の外観特徴に基づく候補推定と、白飛び・低光量・非金属疑い・銀色金属群の `unknown`（判定不能）判定（銀色金属を無理に分類しない）
- **外部マルチモーダル AI 比較 (`FR-07`, `FR-08`, `FR-11`, `FR-12`, `FR-13`)**
  - スキャンごとの明示的同意後にのみ ROI 2 画像＋特徴量を FastAPI ゲートウェイへ送信（再撮影時に同意と前回結果を自動リセット）
  - ゲートウェイ未設定でも全オフライン機能が利用可能、クライアント認証トークンは Keychain 保存
  - 正常応答・モデル拒否・認証エラー・タイムアウト・通信エラー・形式不正を区別し、同一 `scan_id` でローカル結果と比較表示
- **正解登録・JSON エクスポート・評価 (`FR-09`, `FR-10`, `AT-08`, `AT-10`)**
  - 正解ラベル（7 クラスまたは `unconfirmed`）を推定結果と分離して記録
  - スキーマバージョン付き JSON エクスポート・読み戻し検証・評価レポート自動生成

## クイックスタート

### 1. コア Swift パッケージの単体テスト（macOS）

```bash
swift test --package-path ios/MetalScannerCore
```

### 2. iOS アプリのプロジェクト生成・ビルド（Xcode + XcodeGen）

> 暫定ターゲット: iOS 18.0+（`ios/MetalScannerApp/project.yml` で調整可能）

```bash
brew install xcodegen
cd ios/MetalScannerApp
xcodegen generate
open MetalScannerApp.xcodeproj
```

Xcode で開発チーム（Signing & Capabilities）を設定し、iPhone 17 実機を選択してビルド・実行してください。

### 3. FastAPI 外部 AI ゲートウェイの起動

```bash
cd server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
# .env に OPENAI_API_KEY と GATEWAY_AUTH_TOKEN を設定
uvicorn app.main:app --host 127.0.0.1 --port 8000
```

> **セキュリティ注意 (`NFR-04`, `NFR-05`)**: `OPENAI_API_KEY` はサーバー側のみで管理し Git に登録しないでください。実機から接続する際は TLS（HTTPS）終端とアクセス制限のある環境を使用し、無認証でインターネットに公開しないでください。

### 4. ゲートウェイ・評価ツールの単体テスト

```bash
cd server
python3 -m unittest discover -s tests -v
cd ..
python3 -m unittest discover -s tools/tests -v
```

### 5. 評価レポートの生成

```bash
python3 tools/evaluate_scans.py path/to/exported_json_dir --output report.md
```

## 暫定前提（要件定義書 12 章）

以下の未確定事項は PoC 開始時の暫定設定としています。

- iOS 最低対応バージョン: `18.0`（`ios/MetalScannerApp/project.yml` で変更可能）
- 外部 AI モデル: 環境変数 `OPENAI_MODEL` で切り替え可能（デフォルト: `gpt-4.1-mini`）
- リポジトリ公開範囲・ライセンス: Private 想定・未確定
