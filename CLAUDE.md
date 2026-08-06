# CLAUDE.md — MuseScore Audio Sync

MuseScore 4 の譜面再生と外部音源ファイル（mp3/wav 等）をタイミング同期させて一緒に再生するツール。
正式なアプリ名は未定。進行中の計画・フェーズ・決定事項ログは `PLAN.md` を参照。

**実装状況**: Phase 0（スパイク）〜 Phase 2（同期再生）完了・マージ済み（PR #1 = ヘルパー、PR #2 = プラグイン）。
Phase 3 は実使用のフィードバック駆動で進める。

## 構成

| パス | 内容 |
|-----|------|
| `audio-sync-helper/` | Swift ヘルパーアプリ（SwiftUI、メニューバー常駐、Bundle ID: `jp.co.shlab.audio-sync-helper`） |
| `plugin/AudioSync.qml` | MuseScore 4 プラグイン本体 |
| `spike/` | Phase 0 検証用の使い捨てコード（検証プラグイン + テストサーバ。ポート 9873 をヘルパーと共有しているので同時起動しない） |

- ヘルパーが `127.0.0.1:9873` で HTTP を listen し、AVFoundation（`AVAudioPlayer`）で音源を再生する
- プラグインは `XMLHttpRequest` でヘルパーを制御する。API 契約（`load / play / pause / stop / seek / volume / rate / status`）は PLAN.md の「HTTP API 契約」節が正
- **全リクエストに `X-AudioSync-Client` ヘッダが必要**（Web ページからの乗っ取り防止。`Host` 検証と `Origin`/`Referer`/`Sec-Fetch-*` 拒否も併用。詳細は PLAN.md「リクエストの受け入れ条件」と `HelperHTTPServer` のクラスコメント）。curl で叩くときは `-H 'X-AudioSync-Client: musescore-plugin'` を付ける

### 同期の仕組み（プラグイン側の要点）

- `Cursor.time(true)` で選択位置の演奏時刻(ms)を計算 → ヘルパーを「演奏時刻 + アンカー」へシーク → `cmd("play")` と `/play` を同時発火
- 選択の3系統: 範囲選択は `rewind(SELECTION_START)`、単音選択は親辿り + `rewindToTick()`、選択なしは `cmd("rewind")` で先頭から
- **アンカーオフセット**: 「譜面の 0ms = 音源の何ms」を譜面ごとに INI へ永続化（音源パスも同様）
- **stagger**: アンカーが負で音源開始位置が 0 より手前になる場合、譜面を先行発火し Timer で音源を遅延発火
- **pause ガード**: `cmd("play")` はトグルのため、譜面終了後の ⏸ で譜面が再始動しないよう「音源位置 − アンカー > `Score.duration`×1000 + 1秒」なら譜面へ送らない

## ビルド・動作確認

```bash
# ヘルパーのビルド
cd audio-sync-helper
xcodebuild -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -configuration Debug build

# テスト（リクエストの受け入れ条件・HTTP 解析）
xcodebuild test -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -destination 'platform=macOS'

# 配布用ビルド（署名 + notarization + staple → dist/audio-sync-helper-<version>.zip）
tools/release.sh

# ヘルパー API の手動確認（例。識別ヘッダがないと 403 になる）
curl -H 'X-AudioSync-Client: musescore-plugin' "http://127.0.0.1:9873/status"
```

- テストは **Swift Testing**（`import Testing`）。ターゲットは `audio-sync-helperTests`、`@testable import audio_sync_helper` で内部 API を叩く
- **次の3つを変更したらテストも必ず更新する**。いずれも壊れても通常利用では気付けない（プラグインからは今までどおり動き、Web ページからの乗っ取りにだけ穴が開く）ため、テストが唯一の防波堤
  - 受け入れ条件（`rejectionReason(for:)`）
  - レスポンスヘッダ（`responseHead(status:contentLength:)`）— **CORS 許可ヘッダを足さないこと**
  - 拒否レスポンスのボディ（`process(_:)` の 400 / 403 は `minimalErrorBody`）
- **`xcodebuild test` はホストアプリを起動するため、テスト中はポート 9873 を掴む**。ヘルパー本体を起動したままテストしても実害はない（`NWListener` が失敗して `isRunning = false` になるだけ）が、「テスト中だけプラグインが繋がらない」ことはある
- モジュール全体が `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` のため、テストの suite には `@MainActor` を付ける
- ガードを直したら、**わざと壊してテストが落ちることを確認する**（ミューテーションテスト）。テストが空振りしていないことの担保になる

## 配布（tools/release.sh）

**手順・落とし穴の全体は `docs/RELEASING.md` が正。** リリース作業をするときはそちらを読むこと。
ここにはコードを触るときに知っておくべき点だけ残す。

- **プラグインとヘルパーのバージョンは常に揃えて上げる**（`plugin/AudioSync.qml` の `version` と Xcode の `MARKETING_VERSION`）。利用者は両者をセットで更新する必要があるため、番号がずれていると「どれとどれが対なのか」が分からなくなる
- **`xcodebuild build` の成果物は配布できない**。`com.apple.security.get-task-allow`（デバッガ接続を許すエンタイトルメント）が残り、notarization が Invalid で弾かれる。必ず `archive` + `exportArchive`（`method: developer-id`）を使う。スクリプトは提出前にこれを検査する
- **`notarytool submit --wait` は Invalid でも終了コード 0 を返す**。`status: Accepted` を自前で確認しないと、公証されていない .app を配ってしまう
- 認証情報は `~/Documents/develop/shlab-context/secrets/shared/`（App Store Connect API キー）。環境変数 `SECRETS_DIR` で変更可。**リポジトリには置かない**
- シェルスクリプトで `cmd | grep -q` を書かないこと。grep が先に終了して上流が SIGPIPE で落ち、`set -o pipefail` に引っかかる（実際にこれで誤検知した）

## MuseScore プラグイン開発の運用知識（Phase 0〜2 で確認済み）

- プラグインの置き場所は `~/Documents/MuseScore4/Plugins/`（symlink 可）。有効化は MuseScore の [ホーム] → [プラグイン]
- **この環境では `plugin/AudioSync.qml` が symlink でインストール済み**。リポジトリ側を編集すればそのまま反映される
- **QML を編集したら MuseScore の再起動が必要**（プラグインがキャッシュされるため）
- プラグインの設定は `~/Documents/MuseScore4/Plugins/audio-sync.ini`（譜面ごとの音源パス・アンカー、音量、`helperAppPath`、`language`）
- **同期精度の検証は「譜面自身を MP3 書き出しした音源」で行う**のが確実（テンポ完全一致なので、ズレるとフランジャー的に聞こえて一発で分かる）
- 検証環境: MuseScore Studio 4.7.3 / macOS

## 技術的制約（設計の前提。詳細と経緯は PLAN.md）

- macOS 版 MuseScore 4 に QtMultimedia は同梱されておらず、**プラグイン QML から音声再生は不可** → 外部ヘルパー必須
- プラグイン API に再生中の位置取得手段はない。**本体のスペースキー・再生ボタンは検知不可**（`onScoreStateChanged` は発火しない）→ 同期再生はプラグインのトランスポート経由のみ
- `Cursor.rewind(SELECTION_START)` は**範囲選択でのみ機能**する。単音選択（`Selection.isRange == false`）では選択要素の親を辿って Segment の tick を取得し `rewindToTick()` を使う
- **`Score.lastSegment`（終止線）の tick へ `rewindToTick` したカーソルの `time()` は MuseScore ごとクラッシュする**（ネイティブ層の null 参照で JS の try/catch では防げない）。譜面の演奏時間が欲しいときは `Score.duration`（秒）を使う
- ヘルパーは **App Sandbox 無効**（プラグインから渡される任意パスの音声ファイルを開くため。Developer ID 配布に sandbox は必須ではない）、`LSUIElement = YES`（Dock 非表示）

## ローカライズ

**英語が基準**（利用者の大半は musescore.org 経由の英語圏）。日本語は上書きとして持つ。
UI 文言を追加したら、必ず両方に入れること。

| 対象 | 方式 |
|---|---|
| Swift ヘルパー | `Localizable.xcstrings`（String Catalog）。キーは `snake_case`、`en` が sourceLanguage |
| Swift の参照 | **生成シンボルを使う**（`Text(.noAudioLoaded)` / `String(localized: .quit)`）。文字列リテラル（`Text("no_audio_loaded")`）は書かない |
| QML プラグイン | ファイル内の `_ja` 対応表 + `_t("English text")` |

- **QML で `qsTr()` + `.qm` は使えない**。プラグインは musescore.org から **`.qml` 単体**でダウンロードされるため、翻訳ファイルを同梱して配れない。そのため実行時に `Qt.locale()` を見て JS の対応表から引いている
- QML 側は**英語の原文がそのままキー**（`_ja` に無ければ英語が出るので、訳し忘れても壊れない）。プレースホルダは `.arg()`
- Swift 側で新しい言語を足すときは pbxproj の `knownRegions` にも追加する
- **`console.log` も英語**にする（英語話者がバグ報告に貼り付けるため）
- **`STRING_CATALOG_GENERATE_SYMBOLS = YES` なので、キーは camelCase のシンボルとして生成される**
  （`no_audio_loaded` → `.noAudioLoaded`、パラメータ付きは関数 `.serverListening(_:)`）。
  文字列リテラルで書くとタイプミスがコンパイルを通り、実行時にキーがそのまま表示される
- **パラメータ付きの文言は `LocalizationTests` で必ず固定する**。生成コードが
  `defaultValue: "\(arg1)"` の形になるため、翻訳が引けないと**引数だけが出る**
  （"Listening on 127.0.0.1:9873" ではなく "127.0.0.1:9873"）という、UI を見ないと
  気付けない壊れ方をする
- **QML の文言を追加・変更したら `tools/check-translations.py` を実行する**。訳し漏れ・
  消し忘れ・プレースホルダ（`%1`）の不一致を検出する。QML は `_t("Anchorr")` のような
  タイプミスがコンパイルも実行も通り、**英語のタイプミスがそのまま画面に出る**ため、
  Swift 側の `LocalizationTests` に相当する防波堤がこれになる
- **訳文を QML ソースへ文字列連結で埋め込まないこと**。`Qt.createQmlObject` に渡す文字列に
  訳文を混ぜると、`"` や `\` を含む訳文でパースが落ちる。プロパティは生成後に代入する
  （FileDialog のタイトルで実際に踏みかけた）
- **QML 側は `audio-sync.ini` の `language` で言語を固定できる**（`ja` / `en`。空なら自動判定。
  未対応の値はログに残して自動判定へ戻す）。
  MuseScore 内で `Qt.locale()` が何を返すかは環境依存なので、自動判定だけに頼らない
  （MuseScore 4.7.3 / macOS では自動判定が効くことを実機確認済み）
- 確認方法:
  ```bash
  # ヘルパーを英語で起動（ja に変えれば日本語）
  audio-sync-helper.app/Contents/MacOS/audio-sync-helper -AppleLanguages '(en)'
  # コンパイル結果の確認
  plutil -p audio-sync-helper.app/Contents/Resources/ja.lproj/Localizable.strings

  # QML 側は ini で切り替えるのが確実（MuseScore の再起動が必要）
  echo 'language=en' >> ~/Documents/MuseScore4/Plugins/audio-sync.ini

  # QML の翻訳の整合性
  tools/check-translations.py
  ```
  プラグインは起動時に `[AudioSync] locale=... lang=...` をログに出すので、判定結果を確認できる

## コーディング規約

- iOS/macOS 共通規約（ハブの CLAUDE.md）に準拠: SwiftUI ファースト、`///` 形式の日本語ドキュメンテーションコメント、マジックナンバーの定数化
- Git: GitHub Flow（`feature/*` → `main` への PR）
