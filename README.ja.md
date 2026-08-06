# MuseScore Audio Sync

MuseScore 4 の譜面再生と外部音源（mp3/wav 等）をタイミング同期させて一緒に再生するツール。

> **動作環境: macOS 専用。MuseScore Studio 4.6 以降。**
> プラグイン単体では動かず、音声再生を担う macOS アプリと組み合わせて使います（[仕組み](#仕組み)）。
> Windows / Linux には未対応です。

譜面の**任意の小節を選択して再生すると、音源がその位置へ自動シークされて譜面と同時に鳴ります**。
既存の類似プラグイン（頭出しの同時スタートのみ）との最大の違いがこの「途中からの同期再生」です。

![47小節目の音符を選んで再生すると、音源が 1:32 へジャンプして譜面と一緒に進む](docs/demo.gif)

**[最新リリースをダウンロード](https://github.com/hoshi005/musescore-audio-sync/releases/latest)** ·
[musescore.org のプラグインページ](https://musescore.org/ja/node/394997) ·
[English README](README.md)

## 仕組み

MuseScore 4 のプラグイン（QML）は音声を再生できないため（QtMultimedia 非同梱）、
音声再生を担う常駐ヘルパーアプリと HTTP で連携する2コンポーネント構成です。

```
┌─────────────────────────┐          ┌──────────────────────────┐
│ MuseScore 4             │   HTTP   │ audio-sync-helper        │
│ ┌─────────────────────┐ │ localhost│  (メニューバー常駐)       │
│ │ AudioSync.qml       │─┼─────────▶│  AVFoundation で再生     │
│ │ 選択位置の演奏時刻を │ │  :9873   │  load/play/pause/seek/   │
│ │ 計算して音源をシーク │ │          │  volume/rate/status      │
│ └─────────────────────┘ │          └──────────────────────────┘
└─────────────────────────┘
```

- プラグインが `Cursor.time(includeRepeats)` で選択位置の演奏時刻(ms)をテンポマップから計算
- ヘルパーの音源を「演奏時刻 + アンカーオフセット」へシークしてから、譜面と音源を同時発火
- テンポが一定で楽譜のテンポ記号と一致している音源（DAW 打ち込み・クリック録音等）が前提

## 必要環境

- macOS（Apple Silicon / Intel）
- MuseScore Studio 4.6 以降（4.7.3 で開発・検証）

## セットアップ

どちらのファイルも[最新リリース](https://github.com/hoshi005/musescore-audio-sync/releases/latest)ページにあります。
**両方必要です**（プラグイン単体では音を鳴らせません）。

1. **ヘルパーを入れる** — `audio-sync-helper-<version>.zip` を展開し、`audio-sync-helper.app` を
   アプリケーションフォルダに移して起動。メニューバーに波形アイコンが出ます。

   Apple の公証済みなので、右クリックで開くような操作は不要です。

2. **プラグインを入れる** — `AudioSync.qml` を `~/Documents/MuseScore4/Plugins/` に置き、
   MuseScore を起動して [ホーム] → [プラグイン] で **Audio Sync** を有効化。

3. **ヘルパーの場所をプラグインに教える**（任意。「ヘルパー起動」ボタンを使う場合）

   `~/Documents/MuseScore4/Plugins/audio-sync.ini` の `helperAppPath` に
   `audio-sync-helper.app` の絶対パスを設定。

### ソースからビルドする場合

ヘルパーを改造したいときだけ必要です。

```bash
cd audio-sync-helper
xcodebuild -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -configuration Debug -derivedDataPath build build
ln -s "$(pwd)/../plugin/AudioSync.qml" ~/Documents/MuseScore4/Plugins/AudioSync.qml
```

## 更新するとき

**ヘルパーとプラグインは必ずセットで更新し、MuseScore を再起動してください。**

MuseScore はプラグインの QML をキャッシュするため、再起動しないと古いプラグインが
動き続けます。ヘルパーだけ新しくして再起動を忘れると、両者のバージョンが食い違って
接続できなくなります（🔴 や 🟠 の表示になります）。

うまくつながらないときは、メニューバーの波形アイコンをクリックしてヘルパー側の
表示を確認してください。「拒否したリクエスト: …」が出ていれば、バージョンの
食い違いが原因です。

## 使い方

1. ヘルパーを起動（メニューバーに波形アイコンが出ます）
2. MuseScore で譜面を開き、プラグインから Audio Sync を実行
3. 「音源を選択…」で同期したい音源ファイルを選ぶ（譜面ごとに記憶されます）
4. 音源にカウントインや無音がある場合は**アンカー**を調整（譜面の 0ms = 音源の何ms か。±60秒、10ms 刻み）
5. 譜面の好きな小節（音符）をクリックして **▶ 選択位置から同期再生**

動作確認には「譜面自身を [ファイル] → [書き出し] で MP3 化した音源」を使うのが確実です
（テンポが完全一致するため、ズレがあれば即座に分かります）。

## セキュリティ

ヘルパーは `127.0.0.1:9873` でのみ待ち受けます（LAN の他端末からは接続できません）。

加えて、ユーザーが開いた Web ページの JavaScript から操作されないよう、
次をすべて満たすリクエストだけを受け付けます（満たさない場合は `403`）。

- `Host` が `127.0.0.1:9873` / `localhost:9873`（DNS リバインディング対策）
- `X-AudioSync-Client` ヘッダが付いている（ブラウザはクロスオリジンでカスタムヘッダを付けられない）
- `Origin` / `Referer` / `Sec-Fetch-*` を含まない（`<img>` や `<form>` 経由の経路を遮断）

レスポンスに CORS 許可ヘッダは付けないため、ブラウザから結果を読むこともできません。

## 表示言語

プラグイン・ヘルパーとも **英語が既定**で、システムの言語が日本語のときは日本語で表示されます。

プラグインの言語を固定したい場合は、`~/Documents/MuseScore4/Plugins/audio-sync.ini` の
`language` に `en` または `ja` を設定して MuseScore を再起動してください。

他の言語の追加も歓迎します（文字列の持ち方は `CLAUDE.md` を参照）。

## 制約

- **同期再生は必ずプラグインの ▶ から**。MuseScore 本体のスペースキー再生はプラグインから検知できません
- 音源はテンポ一定・楽譜一致が前提（テンポが揺れる人間の演奏録音への対応は将来構想）
- 別の譜面に切り替えたときはプラグインを開き直してください（スコア切り替えイベントが取得できないため）

## リポジトリ構成

| パス | 内容 |
|-----|------|
| `audio-sync-helper/` | Swift ヘルパーアプリ（SwiftUI、メニューバー常駐） |
| `plugin/AudioSync.qml` | MuseScore 4 プラグイン |
| `spike/` | 技術検証用の使い捨てコード（Phase 0） |
| `PLAN.md` | 開発計画・API 契約・決定事項ログ |
| `docs/RELEASING.md` | リリース手順と落とし穴のまとめ |
| `docs/demo.gif` | 冒頭で使っているデモ画像 |
| `CLAUDE.md` | 開発者向けの技術情報・制約まとめ |
| `LICENSE` | GNU General Public License v3.0 |

## 開発状況

Phase 0（技術検証）〜 Phase 2（同期再生の実装）まで完了。
現在は Phase 3（実使用のフィードバックに基づく調整機能の熟成）。詳細は `PLAN.md` を参照。

## ライセンス

**GNU General Public License v3.0**（プラグイン・ヘルパーとも）。詳細は [LICENSE](LICENSE) を参照。

Copyright (C) 2026 SH Lab (Susumu Hoshikawa)

MuseScore Studio 本体が GPL-3.0 であり、プラグインは同じライセンスで配布するのが
エコシステム上もっとも摩擦が少ないため、リポジトリ全体を GPL-3.0 で統一しています
（ヘルパーは HTTP 越しの別プロセスなので技術的には分離できますが、
1リポジトリ2ライセンスは利用者の判断コストが上がるため採りませんでした）。
