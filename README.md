# Kinora

VLC のように何でも再生でき、Roon のように作品を眺めて辿れる動画プレーヤー（SwiftUI）。iPhone 版（iOS 26）と Mac 版（macOS 26）があります。

## ビルド

Xcode で `Kinora.xcodeproj` を開き、スキーム `Kinora`（iPhone）か `KinoraMac`（Mac）を選んで実行。初回は VLCKit（vlckit-spm 3.6, 約 780MB）を Swift Package として取得します。

コマンドラインの場合:

    # iPhone（シミュレータ）
    xcodebuild -project Kinora.xcodeproj -scheme Kinora \
      -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
      -clonedSourcePackagesDirPath .spm -derivedDataPath .build build

    # Mac
    xcodebuild -project Kinora.xcodeproj -scheme KinoraMac \
      -destination 'platform=macOS' \
      -clonedSourcePackagesDirPath .spm -derivedDataPath .build build
    open .build/Build/Products/Debug/Kinora.app

    # ユニットテスト（FilenameParser / MKVReader / Subtitles）
    ./Tests/run.sh

- iPhone 実機: Signing & Capabilities でチームを選び、Bundle ID（com.example.kinora）を自分のものに変えてください。
- Mac: アドホック署名・サンドボックスなし（任意のフォルダや NAS を直接読むため）。配布するときは Developer ID で署名し、公証してください。Bundle ID は com.example.kinora.mac。

## Mac 版

- ライブラリ: 「フォルダを追加…」（⇧⌘O）で指定したフォルダを丸ごと監視して並べます。ファイルはコピーしません（初期値は ~/Movies）。
- ファイルを開く: ⌘O、Finder の「このアプリケーションで開く」、Dock / ウインドウへのドラッグ＆ドロップ。複数ファイルは続けて再生し、フォルダはライブラリに加え、字幕ファイルは再生中の動画に重ねます。
- ネットワーク: ⌘N で URL を開く。WebDAV・SMB・UPnP の共有は「フォルダとネットワーク」から追加。
- プレーヤーは独立したウインドウで、映像の縦横比に合わせて大きさが変わります。再生中はライブラリの下にミニプレーヤーが出ます。
- シグナルパス（I キー）: ソース → デコード → HDR 変換 → スケーリング → ディスプレイ（EDR / ProMotion）と、音声 → 出力機器（Core Audio: 内蔵スピーカー・USB DAC・HDMI など）を表示します。

### キーボード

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
| [ / ] / = | 速度を下げる / 上げる / 等速 |
| A | 表示サイズ（全体 / 拡大 / 引き伸ばし） |
| L | A-B リピート |
| N | 次へ |
| I | シグナルパス |
| S | スナップショット（~/Pictures/Kinora） |
| Esc | フルスクリーン解除 / パネルを閉じる |

トラックパッドの縦スクロールで音量、横スクロールで 5 秒単位のシークができます。

## 構成

- `Shared/` iPhone と Mac で共通
  - `Library/` ライブラリ（スキャン・ファイル名解析・MKV/MP4 解析・TMDB・Focus 絞り込み・画像キャッシュ）
  - `Sources/` WebDAV・SMB・UPnP（libVLC のディスカバリ）・Keychain
  - `Player/` 再生エンジン（AVFoundation / libVLC を自動選択・自動フォールバック）、字幕パーサー、シグナルパス
  - `Platform/` UIKit / AppKit の差（画像・ビュー・ディスプレイ・音声出力・寸法）
  - `Views/` ホーム・ライブラリ・詳細・ソース・検索・設定・プレーヤーのパネル
- `Kinora/` iPhone 版のアプリとプレーヤー画面
- `KinoraMac/` Mac 版のアプリ（メニュー・ショートカット）、サイドバーのライブラリウインドウ、プレーヤーウインドウ
