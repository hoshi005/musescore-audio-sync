# Audio Sync の Codex 作業ガイド

最初に [CLAUDE.md](CLAUDE.md) を読み、設計・開発規約・Git 運用に従う。Claude Code と共通のルールはそちらに記録する。
ハブ経由でも、このリポジトリのルートで `git status --short` を確認し、既存の変更を保つ。依頼のない他アプリへの横展開は行わない。

MuseScore の QML プラグインと macOS ヘルパーの変更範囲を区別する。通信の変更前に [PLAN.md](PLAN.md) と CLAUDE.md のテスト更新条件を確認する。

## 変更後の確認

ヘルパーのテストは次のコマンドで実行する。QML との連携は MuseScore 上で別途確認する。ポートが競合するため `spike/` のサーバーとは同時に起動しない。

```sh
(cd audio-sync-helper && xcodebuild test -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -destination 'platform=macOS')
```

実行した検証の結果と、未確認の項目を分けて報告する。
