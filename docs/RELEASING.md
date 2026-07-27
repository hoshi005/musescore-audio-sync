# リリース手順

次のバージョンを出すときの手順と、過去に踏んだ落とし穴のまとめ。
初回リリース（v0.3.0、2026-07-27）で確立した流れをそのまま書いている。

## 手順

### 1. バージョンを揃える

**プラグインとヘルパーは必ず同じ番号にする。** 利用者は両者をセットで更新する必要があり、
番号がずれていると「どれとどれが対なのか」が分からなくなる。

| 対象 | 場所 |
|---|---|
| プラグイン | `plugin/AudioSync.qml` の `version:` |
| ヘルパー | Xcode の `MARKETING_VERSION`（pbxproj 内の4箇所すべて） |

まだ実使用のフィードバックが十分でないうちは 0.x を維持する。1.0 を名乗ると以降の変更が
全部 1.x になり、「最初の公開版」であることが伝わらなくなる。

### 2. 配布ビルドを作る

```bash
tools/release.sh
```

ビルド（archive）→ Developer ID 書き出し → notarization → staple → `dist/audio-sync-helper-<version>.zip`
までを通しで行う。notarization に数分かかる。

認証情報は `~/Documents/develop/shlab-context/secrets/shared/`（App Store Connect API キー）から
読む。**リポジトリには置かない。** 場所を変えるときは環境変数 `SECRETS_DIR` で指定する。

### 3. ダウンロード後の挙動を確認する

zip を展開し、**ダウンロード相当の隔離属性**を付けて Gatekeeper に判定させる。
ここが `accepted / source=Notarized Developer ID` なら、利用者は右クリックなしで起動できる。

```bash
cd $(mktemp -d) && ditto -x -k ~/path/to/audio-sync-helper-<version>.zip .
xattr -w com.apple.quarantine '0081;00000000;Safari;' audio-sync-helper.app
spctl --assess --type execute --verbose=4 audio-sync-helper.app
```

### 4. GitHub Releases に公開する

**ヘルパーの zip とプラグインの `.qml` を両方添付する。** musescore.org から来る利用者は
git を使わない人も多く、1ページで両方揃う方が親切。

```bash
gh release create v<version> \
  dist/audio-sync-helper-<version>.zip \
  plugin/AudioSync.qml \
  --title "v<version> — ..." \
  --notes-file <リリースノート>
```

リリースノートは英語（正）+ 日本語。次の3点は毎回目立つ位置に置く。

- **両方必要**（プラグインだけでは音が鳴らない）
- **更新時は両方入れ替えて MuseScore を再起動**（QML がキャッシュされるため）
- **macOS 専用 / MuseScore Studio 4.6 以降**

### 5. musescore.org のプラグインページを更新する

掲載ページ: https://musescore.org/ja/node/394997

Download / Changelog は GitHub Releases の URL を指しているので、**通常のリリースでは
更新不要**。動作環境や説明が変わったときだけ編集する。

## 落とし穴（すべて実際に踏んだもの）

### notarization

- **`xcodebuild build` の成果物は配布できない。** `com.apple.security.get-task-allow`
  （デバッガ接続を許すエンタイトルメント）が残り、notarization が **Invalid** で弾かれる。
  必ず `archive` + `exportArchive`（`method: developer-id`）を使う。
  `release.sh` は提出前にこれを検査する
- **`notarytool submit --wait` は Invalid でも終了コード 0 を返す。** `status: Accepted` を
  自前で確認しないと、公証されていない `.app` をそのまま配ってしまう
- 失敗したら `xcrun notarytool log <submission-id> --key ... --key-id ... --issuer ...` で
  理由が読める。`release.sh` は失敗時に自動で表示する

### 署名素材

- notarization の認証は **TestFlight 用の App Store Connect API キーがそのまま使える**
  （App用パスワードを別途発行する必要はない）
- ただし **`secrets/shared/` に Developer ID Application の `.p12` は無い**。
  いまはこの Mac のキーチェーンにある証明書で署名している。**CI 化や Mac 移行のときは
  書き出しが必要**になる

### musescore.org

- **Short name に記号は使えない。** `audio-sync` はハイフンで弾かれ、`audiosync` にした
- License 欄は名前ではなく **URL** を求められる（`.../blob/main/LICENSE` を入れた）
- Screenshot も外部 URL。リポジトリに画像を置いて `raw.githubusercontent.com` の URL を使う
- API compatibility = `4.x`、Plugin categories = `Playback`

### シェルスクリプト

- `cmd | grep -q` を書かないこと。grep が先に終了して上流が SIGPIPE で落ち、
  `set -o pipefail` に引っかかる。出力を変数に受けてから判定する
  （これで「Hardened Runtime が無効」と誤検知した）

## 未了

- **デモ GIF** — 「途中の小節からの同期再生」を動きで見せる。画面収録が必要。
  GIF には音がないので、**プラグインの再生位置カウンタが 0:00 ではない値から始まり、
  譜面と一緒に進む**ところを見せるのが要点
