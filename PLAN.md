# PLAN.md — MuseScore Audio Sync

MuseScore 4 の譜面再生と、外部音源ファイル（mp3 / wav 等）をタイミング同期させて一緒に再生するためのツール。
MuseScore 4 プラグイン（QML）と、音声再生を担う自作 Swift ヘルパーアプリ（macOS 常駐）の2コンポーネント構成。

- **フォルダ名**: `musescore-audio-sync`（正式なアプリ名は後で命名。Drumio / Komio / Multivio 方式）
- **開発環境**: macOS / MuseScore Studio 4.7.3 で検証
- **想定音源**: テンポが一定で楽譜のテンポ記号と一致しているもの（DAW 打ち込み・クリック録音等）

---

## 背景・調査結果（2026-07-08 時点）

### なぜ自作するか

既存プラグイン（Audio Companion / VLC Sync）は VLC を外部バックエンドとして HTTP で操る方式だが、使い勝手に難がある。ソースを読んで確認した実態:

- 同期の実装は「`cmd("play")` と音源再生を同時に叩き、固定オフセット(ms)でずらすだけ」。**途中の小節から再生すると同期しない**
- VLC の HTTP API はシークが**秒単位**で、ms 精度の調整ができない
- VLC のインストールとサーバプロセスの起動管理が必要

### 技術的な前提（検証済みの事実）

1. **QML の `MediaPlayer` は使えない**
   macOS 版 MuseScore 4.7.3 のバンドル（`PlugIns/quick`・`Frameworks`）に QtMultimedia が含まれていないことを確認済み。プラグイン内から音声は再生できず、外部プロセスが必須。
2. **再生中の位置をリアルタイム取得する API はない**
   プラグイン API に再生カーソル位置の通知・取得手段がない。再生中のドリフト補正は不可能（テンポ一定前提なら実害なし）。
3. **開始位置の演奏時刻は正確に計算できる**
   `Cursor.time(includeRepeats)` が「そのティックの演奏時刻(ms)」をテンポマップから返す（`utick2utime` ベース、`includeRepeats` は 4.6+）。
   → **選択した小節から再生しても音源側を正確にシークできる**。これが既存プラグインとの最大の差別化点。
4. **プラグインから localhost への `XMLHttpRequest` は可能**
   Audio Companion が同方式で動作している（Linux で実績。macOS では Phase 0 で確認）。

### 参考リソース

- Audio Companion（VLC 方式の先行実装）: https://github.com/Xeena2812/musescore-audio-companion
- MuseScore Plugin API v1 ソース: https://github.com/musescore/MuseScore/tree/master/src/engraving/api/v1
- Plugin API ドキュメント: https://musescore.github.io/MuseScore_PluginAPI_Docs/plugins/html/

---

## アーキテクチャ

```
┌─────────────────────────┐          ┌──────────────────────────┐
│ MuseScore 4.7           │   HTTP   │ Swift ヘルパー(常駐)      │
│ ┌─────────────────────┐ │ localhost│  AVFoundation            │
│ │ QML プラグイン       │─┼─────────▶│  ・load / play / pause   │
│ │ ・トランスポートUI   │ │          │  ・seek(ms) / rate / vol │
│ │ ・Cursor.time() で   │ │          │  ・status (currentTime)  │
│ │   開始時刻を計算     │ │          └──────────────────────────┘
│ │ ・cmd("play") 発火   │ │
│ └─────────────────────┘ │
└─────────────────────────┘
```

### 同期の設計

- 楽譜上の任意の位置の演奏時刻は `Cursor.time()` で取得
- 音源側は「楽譜の 0ms 地点 = 音源の何ms」という**アンカーオフセット1個**を譜面ごとに永続化
- 再生時: `選択位置の time + アンカー + レイテンシ補正` へヘルパーをシーク → `cmd("play")` とヘルパー再生を同時発火
- レイテンシ補正: `cmd("play")` の起動遅延を吸収する調整値（±ms、Phase 0 で実測して初期値を決める）

### HTTP API 契約（バックエンド差し替え可能にするため先に固定）

ヘルパーは `127.0.0.1:<port>` のみ listen。プラグイン側はこの契約だけに依存し、
将来 Windows/Linux 対応が必要になったら同じ API を話す別実装（Flutter / Rust 等）に差し替える。

| エンドポイント | パラメータ | 動作 |
|---|---|---|
| `GET /load` | `path`（絶対パス） | 音源ファイルを読み込む |
| `GET /play` | — | 再生開始 |
| `GET /pause` | — | 一時停止（トグルではない） |
| `GET /stop` | — | 停止して先頭へ |
| `GET /seek` | `ms` | 指定位置(ms)へシーク。停止中でも有効。負値は 0 にクランプ、`durationMs` 以上は `ok: false`（プラグイン側でアンカー計算が音源末尾を超えたことを検知できるようにする） |
| `GET /volume` | `value`（0.0–1.0） | 音量設定 |
| `GET /rate` | `value`（0.5–2.0） | 再生レート設定（Phase 1 で実装済み。プラグイン側 UI は Phase 4） |
| `GET /status` | — | JSON: `{state, positionMs, durationMs, path, volume, rate}` |

- レスポンスは全エンドポイント共通で `/status` と同じ JSON を返す（プラグイン側の状態同期を単純化）
- **確定事項（Phase 1）**: ポートは `9873`。`/rate` も実装済み（0.5〜2.0、`enableRate`）

#### ステータスコードの使い分け（別実装でも揃えること）

| ケース | コード | ボディ |
|---|---|---|
| 正常 | `200` | `{ok: true, ...status}` |
| 未知のエンドポイント・再生系のエラー（`notLoaded` / `fileNotFound` / シーク範囲外 等） | `200` | `{ok: false, error, ...status}` |
| リクエストの形式不正・GET 以外 | `400` | `{ok: false, error}`（status フィールドなし） |
| 受け入れ条件を満たさない（下記） | `403` | `{ok: false, error}`（status フィールドなし） |

- **アプリケーションレベルのエラーは 200 のまま**（クライアントの分岐を単純に保つ Phase 1 の方針を維持）。非 200 は「リクエストそのものを受け付けなかった」場合に限る
- 400 / 403 のボディに再生状態を載せないのは、多層防御の一枚が破れたときに音源の絶対パス等を渡さないため
- **クライアントは非 200 でもボディの `error` を読むこと**。403 は「ヘルパーが動いていない」ではなく「弾かれた」であり、未接続と同一視すると誤った案内（存在しないヘルパーの起動を促す等）につながる

#### リクエストの受け入れ条件（公開前ハードニング。別実装でも必須）

loopback バインドだけでは、**ユーザーが開いた任意の Web ページの JavaScript** から
`http://127.0.0.1:9873/...` を叩けてしまう（ブラウザは loopback 宛にもリクエストを送る）。
そのため、以下をすべて満たすリクエストのみ処理し、満たさないものは `403` を返す。

| 条件 | 防ぐもの |
|---|---|
| `Host` が `127.0.0.1:9873` / `localhost:9873` | DNS リバインディング（攻撃者ドメインを 127.0.0.1 に解決させる手口。同一オリジン扱いになるため CORS が効かない） |
| `X-AudioSync-Client` ヘッダがある（**値は見ない。存在のみ**） | `fetch`／`XMLHttpRequest` からの操作（クロスオリジンのカスタムヘッダは preflight が必要で、本サーバは CORS 許可を返さないため成立しない） |
| `Origin` / `Referer` / `Sec-Fetch-*` を含まない | `<img>` や `<form>` などカスタムヘッダを付けられない経路 |

- レスポンスに `Access-Control-Allow-Origin` を**付けない**（ブラウザから結果を読めないようにする。`/load` のエラー有無でファイルの存在を探る用途も塞ぐ）
- 識別ヘッダの**値は検証しない**。防御力は「クロスオリジンではカスタムヘッダを付けられない」ことに由来し、値の秘匿性には由来しないため、突き合わせても強度は上がらない（プラグインは `musescore-plugin` を送るが、別実装は任意の値でよい）
- 防御対象は「ブラウザ経由の外部サイト」。同一ユーザー権限のローカルプロセスは元より何でもできるため、共有トークン方式は採らない（QML 側にトークンを安全に渡す手段がなく、得られる強度も釣り合わない）
- ヘッダを送りきらない接続は 5 秒で強制的に閉じる（受信ループが残り続けるのを防ぐ）
- QML の `XMLHttpRequest` は `sec-` で始まるヘッダと `Referer` の設定を禁じているため、プラグイン側が誤ってブラウザ由来と誤判定されることはない

### ディレクトリ構成（予定）

```
musescore-audio-sync/
├── PLAN.md
├── README.md            ← 英語（正）
├── README.ja.md         ← 日本語
├── audio-sync-helper/   ← Swift ヘルパーアプリ（Xcode プロジェクト、Bundle ID: jp.co.shlab.audio-sync-helper）
├── plugin/              ← MuseScore 4 プラグイン（.qml）
└── spike/               ← Phase 0 検証用（使い捨て）
```

ヘルパーは App Sandbox **無効**（プラグインから渡される任意パスの音声ファイルを開くため。
Developer ID 配布に sandbox は必須ではない）、`LSUIElement = YES`（メニューバー常駐・Dock 非表示）。

---

## フェーズ計画

### Phase 0: スパイク（半日）— 前提検証

MuseScore 4.7.3 実機で検証（`spike/Phase0Spike.qml` + `spike/spike_server.py`、2026-07-08 実施）。

- [x] プラグインから `localhost` への `XMLHttpRequest` が通る → **OK**。往復 4〜6ms、連続リクエストのサーバ着弾差 1ms 以内
- [x] 選択位置の tick から `Cursor.time()` / `Cursor.time(true)` が取れる → **OK**。tick=5760→6000ms 等、120BPM で計算値と完全一致
  - ⚠️ **単一要素選択（音符クリック）では `rewind(SELECTION_START)` が tick=0 を返す**（範囲選択でのみ正しい tick）。単音選択は選択要素の親を辿って Segment の tick を取得し `rewindToTick()` で時刻化するフォールバックが必要（Phase 2 の実装要件）
- [x] `cmd("play")` の呼び出しレイテンシ → **0〜2ms で即時リターン（非同期発火）**。実際の発音開始までの遅延は体感キャリブレーションで吸収する（Phase 3）
- [x] `pluginType: "dialog"` + `Timer` ポーリング → **OK**。1秒間隔で6分以上安定動作
- [x] スペースキー・本体再生ボタンは検知できない → **確定**（本体再生中も `onScoreStateChanged` は一切発火せず）。同期再生はプラグインのトランスポート経由のみ

- [x] `cmd("play")` は「選択位置から再生」になる → **確認**（目視）
- [x] 単音選択時の親辿り tick フォールバック → **機能確認**。`Note` から親を辿り tick=6720 → `rewindToTick()` で time()=7000ms（120BPM の計算値と完全一致）。`Selection.isRange` で範囲選択かどうか判定可能
- [x] クリック音同時発火での体感ズレ → **ほぼ同時**。レイテンシ補正の初期値は 0ms とし、Phase 3 の調整 UI で微調整する

**Phase 0 完了（2026-07-08）**: 全前提が成立。方式の再検討は不要。

### Phase 1: Swift ヘルパー最小版（1日）

- [x] メニューバー常駐アプリの骨格（SwiftUI + MenuBarExtra、`.window` スタイルで状態表示）
- [x] `Network.framework` で 127.0.0.1 のみ listen する HTTP サーバ → LAN 側 IP から接続できないことを確認済み
- [x] `AVAudioPlayer` による再生。`load / play / pause / stop / seek / volume / rate / status` を実装（rate も enableRate で先行実装）
- [x] App Sandbox は無効にしたためエンタイトルメント不要（プロジェクト作成時に決定済み）

**完了条件クリア（2026-07-08）**: curl で全 API の動作確認済み。
- ms 指定シークが正確（seek 15000 → positionMs 15000）、pause で位置固定、stop で先頭復帰
- 再生終了の検出は delegate ではなく状態参照時に `isPlaying` から導出（`refreshState()`）
- エラーは HTTP 200 + `{ok: false, error: "..."}`（QML 側の分岐を単純化するため） → API 契約に反映
- ポートは **9873** で確定

### Phase 2: QML プラグイン最小版（1〜2日）

- [x] ファイル選択（`Qt.labs.platform` FileDialog）と譜面ごとの永続化（INI。音源パスに加えアンカーオフセットも保存）
- [x] トランスポート UI（再生/一時停止/停止 + 停止中のみ有効な音源シークバー + 音量）
- [x] **選択位置からの同期再生**: `Cursor.time(true)` → ヘルパーへシーク → `cmd("play")` と同時発火。範囲選択・単音選択（親辿りフォールバック）・選択なし（先頭へ巻き戻し）の3系統に対応
- [x] ヘルパー未起動時の起動ボタン（アプリパスは INI の `helperAppPath`）

**完了条件クリア（2026-07-08）**: 譜面自身を MP3 書き出しした音源で検証し、任意の小節選択からの同期再生を確認。

**既知の制限（Phase 3 以降で扱う）**:
- スコア切り替えの検知は `onScoreStateChanged` が実際には発火しないため機能しない。別のスコアで使うときはプラグインを開き直す運用
- アンカー調整 UI は先行実装済み（±60秒、10ms 刻み）。レイテンシ補正との分離や再生中の nudge は Phase 3
- **譜面と音源の長さが違うケース**: 譜面側の再生終了はプラグインから検知できないため、譜面だけ先に終わっても `playState` は "playing" のまま。⏸ が `cmd("play")` トグルで譜面を再始動してしまう事故は「音源位置 − アンカーが譜面終端（`lastSegment` の time）を超えていたら譜面へ送らない」推定ガードで緩和済み。正確な状態分離は Phase 3 で検討
- 負のアンカー（音源が譜面より後から始まる）は stagger（譜面先行発火 + Timer で音源を遅延発火）で対応済み。stagger 中の一時停止→再開は端ケースとして未対応

### Phase 3: 調整機能（使いながら育てる）

- [ ] アンカーオフセットの調整 UI（±10ms 単位の nudge、再生中に効く）と譜面ごとの永続化
- [ ] レイテンシ補正値の設定 UI と永続化
- [ ] 音源音量の調整（MuseScore 側とのバランス取り）
- [ ] 実際の練習で使い、不満が出た順に改善

**完了条件**: 日常の練習で常用できる。

### Phase 4: 任意の拡張（必要になったら）

- 練習用の再生レート変更（`AVAudioEngine` + `AVAudioUnitTimePitch` でピッチ保持）
  ※ 楽譜側のテンポをプラグインから変更する手段の調査が必要
- A-B ループ再生
- ヘルパー側グローバルホットキーで「両方同時再生」トリガー（スペースキー問題の緩和）
- テンポ揺れのある音源への対応（複数アンカーポイント + 区分線形マッピング）

### 公開タスク（musescore.org + GitHub Releases での一般公開）

Phase 4 の「あったら嬉しい」とは別枠。公開前に片付けるもの。

- [x] ローカル HTTP API のハードニング（受け入れ条件の追加、CORS 許可の撤去 — PR #3）
- [x] **HTTP API の自動テスト** — `audio-sync-helperTests` ターゲットを追加し、受け入れ条件（`rejectionReason`）と HTTP 解析（`parseRequest`）を **Swift Testing** のパラメータ化テストで固定（17 テスト / 3 スイート）。XCTest を予定していたが、`@Test(arguments:)` がテーブルドリブンにそのまま合うため Swift Testing を採用（PR #1・PR #3 のレビュー指摘。Phase 4 から前倒し）
- [x] LICENSE の追加 — **リポジトリ全体を GPL-3.0 で統一**（MuseScore 本体が GPL-3.0 で、プラグインを同じライセンスにするのがエコシステム上もっとも摩擦が少ない。ヘルパーは別プロセスなので技術的には分離できるが、1リポジトリ2ライセンスは利用者の判断コストが上がるため採らない）。単体で配布される `plugin/AudioSync.qml` には短いライセンスヘッダを埋め込む
- [x] 英語 README — `README.md` を英語（正）にし、日本語は `README.ja.md` へ退避。相互リンクあり
- [x] macOS 限定・MuseScore 4.6+ という前提を冒頭に明記 — 両言語の README で、タイトル直下の引用ブロックに「macOS 専用 / MuseScore Studio 4.6 以降 / Windows・Linux 未対応」を置いた（利用者の大半は Windows のため、スクロールせずに見える位置に置くのが重要）
- [x] デモ GIF — `docs/demo.gif`（1000px / 12fps / 10.3秒 / 1.5MB）。停止中の `0:00` → ▶ で `1:32` へジャンプ → 譜面カーソルと一緒に進む、という流れを1本で見せる。**GIF は無音なので、再生位置カウンタの動きで同期を証明するのが要点**
- [x] 配布ビルドの自動化 — `tools/release.sh`（archive → Developer ID 書き出し → notarization → staple → 配布 zip）。認証情報は shlab-context の `secrets/shared/` を参照し、リポジトリには置かない
- [x] GitHub Releases で配布 — `v0.3.0`（ヘルパーの zip とプラグインの .qml を両方添付。musescore.org からの利用者は git を使わない前提で、1ページで両方揃うようにする）
- [x] **リポジトリを Public にする** — 2026-07-27 実施。トピック（`musescore-plugin` 等）も設定済み
- [x] musescore.org のプラグインリポジトリへ登録 — https://musescore.org/ja/node/394997 （2026-07-27。Short name は記号不可のため `audiosync`。API compatibility = 4.x、カテゴリ = Playback）

---

## 既知のリスク・制約

| リスク | 影響 | 対策 |
|---|---|---|
| 本体のスペースキー再生と併用すると同期しない | プラグイン経由でしか同期再生できない | 運用でカバー。Phase 4 のグローバルホットキーで緩和 |
| `cmd("play")` の開始レイテンシが毎回ブレる | 補正精度に上限が出る | Phase 0 で実測し、許容できなければ発火順序の工夫を検討 |
| MuseScore のマイナーアップデートでプラグイン API が変わる | プラグインが動かなくなる | API v1 は安定路線だが、動作確認バージョンを README に明記 |
| Swift 製ヘルパーは macOS 専用 | Windows/Linux ユーザーに配布できない | HTTP API 契約を固定してあるので、必要になったら別実装に差し替え |

---

## 決定事項ログ

| 日付 | 決定 | 理由 |
|---|---|---|
| 2026-07-08 | 音声バックエンドは自作 Swift ヘルパー（AVFoundation） | ms 精度のシーク・拡張の自由度。VLC は秒単位シークで不十分。Tactus の AVAudioEngine 知見が活きる |
| 2026-07-08 | テンポ一定・楽譜一致の音源を前提とする | 単一アンカーオフセットで同期が成立し、設計が最もシンプル。テンポ揺れ対応は Phase 4 の拡張として余地を残す |
| 2026-07-08 | プラグイン⇔ヘルパー間の HTTP API 契約を先に固定 | バックエンドを将来差し替え可能にし、クロスプラットフォーム化の選択肢を残す |
| 2026-07-26 | ローカル HTTP API に受け入れ条件（Host 検証・`X-AudioSync-Client` 必須・ブラウザ由来ヘッダの拒否）を追加し、CORS 許可を撤去 | 一般公開にあたり、ユーザーが開いた Web ページの JS からヘルパーを操作・情報取得されるのを塞ぐため。共有トークン方式は QML 側に安全に渡す手段がなく見送り |
| 2026-07-27 | リポジトリ全体を GPL-3.0 に統一 | MuseScore 本体が GPL-3.0。プラグインを同じライセンスにするのがエコシステム上もっとも摩擦が少なく、musescore.org での配布時にも説明が要らない。ヘルパーだけ MIT にする分離は、利用者の判断コストに見合わないため採らない |
| 2026-08-06 | UI を英語基準にし、日本語を上書きとして持つ（プラグイン・ヘルパーとも） | README とリリースは英語化済みだったが UI が日本語のままで、musescore.org から来た英語話者が日本語のパネルに直面していた。QML は .qml 単体配布のため qsTr()+.qm が使えず、実行時ロケール判定 + ファイル内対応表という方式にした |
