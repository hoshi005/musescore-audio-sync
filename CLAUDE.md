# CLAUDE.md — MuseScore Audio Sync

MuseScore 4 の譜面再生と外部音源ファイル（mp3/wav 等）をタイミング同期させて一緒に再生するツール。
正式なアプリ名は未定。進行中の計画・フェーズ・決定事項ログは `PLAN.md` を参照。

## 構成

| パス | 内容 |
|-----|------|
| `audio-sync-helper/` | Swift ヘルパーアプリ（SwiftUI、メニューバー常駐、Bundle ID: `jp.co.shlab.audio-sync-helper`） |
| `plugin/` | MuseScore 4 プラグイン（QML。Phase 2 で作成予定） |
| `spike/` | Phase 0 検証用の使い捨てコード（検証プラグイン + テストサーバ） |

- ヘルパーが `127.0.0.1:9873` で HTTP を listen し、AVFoundation で音源を再生する
- プラグインは `XMLHttpRequest` でヘルパーを制御する。API 契約（`load / play / pause / stop / seek / volume / rate / status`）は PLAN.md の「HTTP API 契約」節が正
- 同期方式: プラグインが `Cursor.time()` で選択位置の演奏時刻(ms)を計算 → ヘルパーをシーク → `cmd("play")` と同時発火

## ビルド・動作確認

```bash
# ヘルパーのビルド
cd audio-sync-helper
xcodebuild -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -configuration Debug build

# ヘルパー API の手動確認（例）
curl "http://127.0.0.1:9873/status"
```

## MuseScore プラグイン開発の運用知識（Phase 0 で確認済み）

- プラグインの置き場所は `~/Documents/MuseScore4/Plugins/`（symlink 可）。有効化は MuseScore の [ホーム] → [プラグイン]
- **QML を編集したら MuseScore の再起動が必要**（プラグインがキャッシュされるため）
- 検証環境: MuseScore Studio 4.7.3 / macOS

## 技術的制約（設計の前提。詳細と経緯は PLAN.md）

- macOS 版 MuseScore 4 に QtMultimedia は同梱されておらず、**プラグイン QML から音声再生は不可** → 外部ヘルパー必須
- プラグイン API に再生中の位置取得手段はない。**本体のスペースキー・再生ボタンは検知不可**（`onScoreStateChanged` は発火しない）→ 同期再生はプラグインのトランスポート経由のみ
- `Cursor.rewind(SELECTION_START)` は**範囲選択でのみ機能**する。単音選択（`Selection.isRange == false`）では選択要素の親を辿って Segment の tick を取得し `rewindToTick()` を使う
- **`Score.lastSegment`（終止線）の tick へ `rewindToTick` したカーソルの `time()` は MuseScore ごとクラッシュする**（ネイティブ層の null 参照で JS の try/catch では防げない）。譜面の演奏時間が欲しいときは `Score.duration`（秒）を使う
- ヘルパーは **App Sandbox 無効**（プラグインから渡される任意パスの音声ファイルを開くため。Developer ID 配布に sandbox は必須ではない）、`LSUIElement = YES`（Dock 非表示）

## コーディング規約

- iOS/macOS 共通規約（ハブの CLAUDE.md）に準拠: SwiftUI ファースト、`///` 形式の日本語ドキュメンテーションコメント、マジックナンバーの定数化
- Git: GitHub Flow（`feature/*` → `main` への PR）
