#!/usr/bin/env python3
"""QML プラグインの翻訳の整合性を検査する。

Swift 側は `LocalizationTests` が文言を固定しているが、QML 側には同等の仕組みが無い。
しかも QML の方が壊れやすく、`_t("Anchorr")` のようなタイプミスはコンパイルも実行も
通ってしまい、**英語のタイプミスがそのまま画面に出る**。目視でしか気付けないため、
ここで機械的に突き合わせる。

検査する内容:

1. `_t("...")` の呼び出しが全て `_ja` 対応表に存在するか（訳し漏れ）
2. 対応表に使われていないキーが無いか（文言変更時の消し忘れ）
3. 原文と訳文でプレースホルダ（%1, %2 …）が一致しているか
   → ズレると `.arg()` が効かず、画面に "%1" がそのまま出る

使い方:
    tools/check-translations.py          # 問題があれば終了コード 1
"""
import re
import sys
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent / "plugin" / "AudioSync.qml"

# ドキュメンテーションコメント中の例。実際の呼び出しではないため除外する。
IGNORED_CALLS = {"English text"}

# 文字列リテラル（エスケープを含む）
STRING = r'"((?:[^"\\]|\\.)*)"'


def main() -> int:
    source = PLUGIN.read_text(encoding="utf-8")

    # 対応表の範囲を切り出す（`_ja` の宣言から `_t` の定義まで）
    start = source.index("readonly property var _ja")
    end = source.index("function _t(")
    table = source[start:end]

    translations = dict(re.findall(rf"{STRING}\s*:\s*\n?\s*{STRING}", table))
    calls = set(re.findall(rf"_t\(\s*{STRING}", source)) - IGNORED_CALLS

    problems = []

    for text in sorted(calls - translations.keys()):
        problems.append(f"訳が無い: _t({text!r})")

    for text in sorted(translations.keys() - calls):
        problems.append(f"使われていない訳: {text!r}")

    for text, translated in sorted(translations.items()):
        want = set(re.findall(r"%\d", text))
        got = set(re.findall(r"%\d", translated))
        if want != got:
            problems.append(
                f"プレースホルダ不一致: {text!r}\n"
                f"    原文 {sorted(want) or 'なし'} / 訳文 {sorted(got) or 'なし'}"
            )

    if problems:
        print(f"{PLUGIN.name}: {len(problems)} 件の問題", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1

    print(f"{PLUGIN.name}: OK（{len(calls)} 箇所の文言、全て訳あり）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
