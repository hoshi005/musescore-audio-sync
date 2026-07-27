#!/bin/bash
#
# audio-sync-helper の配布用ビルドを作る。
#
#   ビルド(Release) → Developer ID 署名 → notarization → staple → zip
#
# 生成物: dist/audio-sync-helper-<version>.zip（GitHub Releases にそのまま添付できる）
#
# 署名・公証をしないと、ダウンロードした人の macOS が Gatekeeper でブロックする
# （「壊れているため開けません」）。回避操作を強いると大半の人はそこで諦めるため、
# 配布物としてはこの工程が必須になる。
#
# 認証情報はリポジトリに置かない。既定では shlab-context の secrets/shared/ を読む。
# 環境変数 SECRETS_DIR で場所を変更できる。
#
# 使い方:
#   tools/release.sh            # バージョンは Info.plist の MARKETING_VERSION
#   tools/release.sh 0.3.0      # バージョンを指定
#
set -euo pipefail

cd "$(dirname "$0")/.."

readonly PROJECT="audio-sync-helper/audio-sync-helper.xcodeproj"
readonly SCHEME="audio-sync-helper"
readonly APP_NAME="audio-sync-helper.app"
readonly BUNDLE_ID="jp.co.shlab.audio-sync-helper"
readonly SIGN_IDENTITY="Developer ID Application: Susumu Hoshikawa (CFBV6A4UV7)"
readonly SECRETS_DIR="${SECRETS_DIR:-$HOME/Documents/develop/shlab-context/secrets/shared}"

readonly BUILD_DIR="build/release"
readonly EXPORT_DIR="$BUILD_DIR/export"
readonly DIST_DIR="dist"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$1"; }
die() { printf '\033[1;31mエラー: %s\033[0m\n' "$1" >&2; exit 1; }

# ── 事前チェック ────────────────────────────────────────────────────────────

log "事前チェック"

# 注意: `... | grep -q` は grep が先に終了して上流が SIGPIPE で落ち、pipefail に
# 引っかかる。出力を変数に受けてから判定すること。
identities=$(security find-identity -v -p codesigning)
[[ "$identities" == *"$SIGN_IDENTITY"* ]] || die "署名証明書が見つからない: $SIGN_IDENTITY"

readonly CREDENTIALS="$SECRETS_DIR/credentials.txt"
[ -f "$CREDENTIALS" ] || die "認証情報が見つからない: $CREDENTIALS（SECRETS_DIR で場所を指定できる）"

KEY_ID=$(grep '^APP_STORE_CONNECT_KEY_ID' "$CREDENTIALS" | cut -d= -f2 | tr -d ' \r')
ISSUER_ID=$(grep '^APP_STORE_CONNECT_ISSUER_ID' "$CREDENTIALS" | cut -d= -f2 | tr -d ' \r')
readonly API_KEY="$SECRETS_DIR/AuthKey_${KEY_ID}.p8"

[ -n "$KEY_ID" ] || die "APP_STORE_CONNECT_KEY_ID が credentials.txt にない"
[ -n "$ISSUER_ID" ] || die "APP_STORE_CONNECT_ISSUER_ID が credentials.txt にない"
[ -f "$API_KEY" ] || die "API キーが見つからない: $API_KEY"

echo "署名証明書 : $SIGN_IDENTITY"
echo "認証情報   : $SECRETS_DIR"

# ── ビルド ──────────────────────────────────────────────────────────────────

log "アーカイブ（Release）"

# `xcodebuild build` ではなく archive + exportArchive を使うこと。
# 通常ビルドの成果物には com.apple.security.get-task-allow（デバッガ接続を許す
# エンタイトルメント）が残り、notarization が Invalid で弾かれる。
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
readonly ARCHIVE="$BUILD_DIR/$SCHEME.xcarchive"

xcodebuild archive \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$BUILD_DIR/derived" \
    | grep -E '^(\*\*|.*error:)' || true

[ -d "$ARCHIVE" ] || die "アーカイブに失敗した: $ARCHIVE"

log "Developer ID で書き出し"

readonly EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>CFBV6A4UV7</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>Developer ID Application</string>
</dict>
</plist>
PLIST

rm -rf "$EXPORT_DIR"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    | grep -E '^(\*\*|.*error:|.*Exported)' || true

readonly APP="$EXPORT_DIR/$APP_NAME"
[ -d "$APP" ] || die "書き出しに失敗した: $APP"

# バージョンは引数優先、なければ書き出した Info.plist から取る
VERSION="${1:-$(defaults read "$(pwd)/$APP/Contents/Info" CFBundleShortVersionString)}"
[ -n "$VERSION" ] || die "バージョンを特定できない"
echo "バージョン : $VERSION"

# ── 署名の確認 ──────────────────────────────────────────────────────────────

log "署名を検証"

# Hardened Runtime とセキュアタイムスタンプは notarization の必須要件
codesign --verify --strict --verbose=2 "$APP"
signature=$(codesign --display --verbose=4 "$APP" 2>&1)
[[ "$signature" == *"(runtime)"* ]] \
    || die "Hardened Runtime が有効になっていない（ENABLE_HARDENED_RUNTIME を確認）"
[[ "$signature" == *"Timestamp="* ]] \
    || die "セキュアタイムスタンプが付いていない（OTHER_CODE_SIGN_FLAGS に --timestamp が必要）"
[[ "$signature" == *"Authority=Developer ID Application"* ]] \
    || die "Developer ID で署名されていない"

# get-task-allow が残っていると notarization が Invalid になる（archive せずに
# 通常ビルドすると混入する）。提出前にここで気付けるようにしておく。
entitlements=$(codesign --display --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null || true)
[[ "$entitlements" != *"get-task-allow"* ]] \
    || die "get-task-allow が含まれている（archive + exportArchive で作り直すこと）"

# ── notarization ────────────────────────────────────────────────────────────

log "notarization に提出（数分かかる）"

readonly UPLOAD_ZIP="$BUILD_DIR/upload.zip"
ditto -c -k --keepParent "$APP" "$UPLOAD_ZIP"

# notarytool は Invalid でも終了コード 0 を返すため、結果を自前で判定する。
# 判定しないと、公証されていない .app をそのまま配ってしまう。
submission=$(xcrun notarytool submit "$UPLOAD_ZIP" \
    --key "$API_KEY" \
    --key-id "$KEY_ID" \
    --issuer "$ISSUER_ID" \
    --wait 2>&1) || true
echo "$submission"

submission_id=$(echo "$submission" | awk '/id: /{print $2; exit}')
if [[ "$submission" != *"status: Accepted"* ]]; then
    echo
    echo "--- notarization ログ ---"
    xcrun notarytool log "$submission_id" \
        --key "$API_KEY" --key-id "$KEY_ID" --issuer "$ISSUER_ID" 2>&1 | head -40
    die "notarization に失敗した（submission id: $submission_id）"
fi

log "公証チケットを添付（staple）"

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

# Gatekeeper が実際に通すかを最終確認する（ここが通れば配布して問題ない）
spctl --assess --type execute --verbose=4 "$APP"

# ── 配布 zip ────────────────────────────────────────────────────────────────

log "配布 zip を作成"

mkdir -p "$DIST_DIR"
readonly DIST_ZIP="$DIST_DIR/audio-sync-helper-$VERSION.zip"
rm -f "$DIST_ZIP"
ditto -c -k --keepParent "$APP" "$DIST_ZIP"

log "完了"
echo "配布物: $DIST_ZIP"
echo "サイズ: $(du -h "$DIST_ZIP" | cut -f1)"
echo
echo "次の手順:"
echo "  1. 別のマシン（または隔離属性を付けて）で開けることを確認"
echo "     xattr -w com.apple.quarantine '0081;00000000;Safari;' <展開した .app>"
echo "  2. gh release create v$VERSION $DIST_ZIP --title ... --notes ..."
