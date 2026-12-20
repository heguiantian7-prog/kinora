# Kinora

[English](README.en.md) | 日本語

A free, open-source SwiftUI video player for macOS 26 and iOS 26 — an alternative to Infuse — that combines VLC-like format versatility (AVFoundation + libVLC) with a Roon-inspired library browsing experience. Features automatic folder/volume watching, MKV/AV1 playback, TMDB metadata enrichment, subtitle rendering, Japanese & English UI, and an interactive audio/video signal path inspector. *(Currently in active development; source build is required.)* → **[Full English README](README.en.md)**

VLC のように多様な形式を再生でき、Roon のように作品を眺めて辿れる SwiftUI 製動画プレーヤーです。iPhone 版（iOS 26）と Mac 版（macOS 26）が 1 つの Xcode プロジェクトに入っています。

**Infuse の代わりになる、無料・オープンソース（MIT）の選択肢**として作っています。VLC 並みの再生力に、VLC にはない作品ライブラリを組み合わせています。

- **サーバー不要**：Plex / Jellyfin などのメディアサーバーを立てずに、ローカルフォルダ・外付けドライブ・NAS（SMB / WebDAV / UPnP）を直接ライブラリ化
- **何でも再生**：MKV / AV1 など AVFoundation が苦手な形式は libVLC で再生。SRT / ASS などの外部字幕にも対応
- **眺めて辿れるライブラリ**：TMDB からポスター・あらすじ・出演者・ジャンルを取得し、作品単位で閲覧
- **無料・広告なし・サブスクなし**：ソースコードはすべて公開

> **注意**: 本プロジェクトは現在開発中です。配布用のビルド済みアプリ（`.dmg` / App Store 版）は提供していないため、ご自身の環境でソースコードからビルドしてご利用ください。

## スクリーンショット

| ホーム画面（Mac 版） | プレーヤー（Mac 版） |
| :---: | :---: |
| ![Kinora ホーム画面](docs/screenshot-home.png) | ![Kinora プレーヤー](docs/screenshot-player.png) |

## 必要な環境

- **Xcode 26 以降**（Liquid Glass API を使用しているため）
- **Mac 版**: macOS 26 以降
- **iPhone 版**: iOS 26 以降
- **ネットワーク接続**: 初回ビルド時に Swift Package として `VLCKit`（`tylerjonesio/vlckit-spm` 3.6.0、**約 780 MB**）をダウンロードします。
- **Mac 版で AV1 動画を扱う場合**: AV1 動画のサムネイル生成には `ffmpeg`（`brew install ffmpeg`）が必要です。

## ビルドと実行

### Xcode から実行する場合
1. `Kinora.xcodeproj` を Xcode で開きます。
2. スキームで `KinoraMac`（Mac 版）または `Kinora`（iPhone 版）を選びます。
3. 実行（⌘R）します。

### コマンドラインからビルドする場合

```bash
# Mac 版（Release ビルド）
xcodebuild -project Kinora.xcodeproj -scheme KinoraMac -configuration Release \
  -destination 'platform=macOS' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build
open .build/Build/Products/Release/Kinora.app

# iPhone 版（シミュレータ。機種名は `xcrun simctl list devices available` で確認）
xcodebuild -project Kinora.xcodeproj -scheme Kinora \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -clonedSourcePackagesDirPath .spm -derivedDataPath .build build

# ユニットテスト（FilenameParser / MKVReader / Subtitles / Codable 後方互換）
./Tests/run.sh
```

### 自分の Mac・iPhone で動かすための署名設定

- **Mac 版**: アドホック署名（`CODE_SIGN_IDENTITY = "-"`）・サンドボックス無効の構成になっています（ローカルフォルダ・外付けドライブ・NAS を直接読むため）。ご自身の Mac で動かすだけであればそのままビルドできます。配布する場合は Developer ID で署名・公証してください。
- **iPhone 実機**: シミュレータはそのままで動きますが、実機に入れる場合は Xcode で `Kinora` ターゲットの **Signing & Capabilities** を開き、以下を変更してください：
  1. **Team** をご自身の Apple ID / Developer チームに変更
  2. **Bundle Identifier**（初期値 `com.example.kinora`）をご自身固有の ID（例: `com.yourname.kinora`）に変更

## 作品情報（TMDB）の設定

作品ポスター・あらすじ・出演者・ジャンルを自動取得するには、[The Movie Database (TMDB)](https://www.themoviedb.org/settings/api) の API キーまたは読み取りアクセストークンが必要です。

1. TMDB にログインし、[API 設定ページ](https://www.themoviedb.org/settings/api) から API キー（または Read Access Token）を取得します。
2. Kinora の **設定 → 作品情報** を開き、キーを入力します（入力したキーは Keychain に保存されます）。
3. 「作品情報を今すぐ取得」を押すと、ライブラリ内の映画・TV 番組のメタデータが取得されます。

## 主な機能（Mac 版）

- **ライブラリ自動監視**: 「フォルダを追加…」（⇧⌘O）で指定したフォルダ（初期値は `~/Movies`）を FSEvents で監視し、追加・削除を自動反映します。外付けドライブの取り外し時は作品を消さずにオフライン表示し、再接続時に自動で復帰します。
- **ファイルを開く**: ⌘O、Finder の「このアプリケーションで開く」、Dock / ウインドウへのドラッグ＆ドロップに対応。複数ファイルは連続再生、フォルダはライブラリ追加、字幕ファイルは再生中の動画に重ねて表示します。
- **ネットワーク再生**: ⌘N で URL を開けます。WebDAV・SMB・UPnP の共有は「フォルダとネットワーク」から追加できます（パスワードは Keychain に保存）。
- **独立プレーヤー & ミニプレーヤー**: 映像のアスペクト比に合わせてウインドウサイズが調整され、再生中はライブラリ下部にミニプレーヤーが表示されます。
- **シグナルパス（I キー）**: ソース → デコード → HDR 変換 → スケーリング → ディスプレイ（EDR / ProMotion）と、音声 → 出力機器（Core Audio: 内蔵スピーカー・USB DAC・HDMI など）を確認できます。

### キーボード操作（Mac 版）

| キー | 動作 |
| --- | --- |
| スペース | 再生 / 一時停止 |
| ← / → | 10 秒戻る / 進む（⇧ で 1 分） |
| ↑ / ↓ | 音量 |
| F / ⌘F / ダブルクリック | フルスクリーン |
| M | ミュート |
| V / B | 字幕 / 音声トラックを切り替え |
| G / H | 字幕を早める / 遅らせる |
| J / K | 音声を早める / 遅らせる |
| `[` / `]` / `=` | 速度を下げる / 上げる / 等速 |
| A | 表示サイズ（全体 / 拡大 / 引き伸ばし） |
| L | A-B リピート |
| N | 次へ |
| I | シグナルパス |
| S | スナップショット（`~/Pictures/Kinora`） |
| Esc | フルスクリーン解除 / パネルを閉じる |

トラックパッドの縦スクロールで音量調整、横スクロールで 5 秒単位のシークができます。

## 構成

- `Shared/` — iPhone と Mac で共通のコード
  - `Models/` — メディアモデル・フォーマットバッジ・書式
  - `Library/` — ライブラリ管理・FSEvents 監視・ファイル名解析・MKV 解析・TMDB・Focus 絞り込み・画像キャッシュ
  - `Sources/` — WebDAV・SMB・UPnP ディスカバリ・Keychain
  - `Player/` — 再生エンジン（AVFoundation / libVLC 自動切替）・字幕パーサー・シグナルパス
  - `Platform/` — UIKit / AppKit 差分吸収
  - `Views/` — ホーム・ライブラリ・詳細・ソース・検索・設定・プレーヤーパネル
- `Kinora/` — iPhone 版アプリ・プレーヤー画面
- `KinoraMac/` — Mac 版アプリ（メニュー・ショートカット）・メインウインドウ・プレーヤーウインドウ
- `Tests/` — パーサーおよび後方互換デコードのユニットテスト（`./Tests/run.sh`）

## 既知の制限

- UI は **日本語・英語** に対応しています（システム言語への自動追従および **設定 → 一般 → 表示言語** からの切り替えが可能）。その他の言語は未対応です。
- Mac 版での **AV1 動画のサムネイル生成** には `ffmpeg` が必要です（VLCKit 3.6 の `VLCMediaThumbnailer` が AV1 でタイムアウトするため、`ffmpeg` をフォールバックとして使用しています）。
- 本物の HDR10 / Dolby Vision 映画や、数千本規模の大規模ライブラリでの実機検証はこれからです。

## ライセンスとクレジット

- **Kinora 本体**: [MIT License](LICENSE)
- **VLCKit**: [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html)（`tylerjonesio/vlckit-spm` 経由で取り込み）
- **TMDB**: This product uses the TMDB API but is not endorsed or certified by TMDB.
