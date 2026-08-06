// Audio Sync — MuseScore の譜面と外部音源を同期再生するプラグイン
// Copyright (C) 2026 SH Lab (Susumu Hoshikawa)
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import MuseScore
import QtQuick
import QtQuick.Controls

/// 譜面と外部音源(mp3/wav 等)を同期再生するプラグイン。
///
/// 仕組み: 選択位置の演奏時刻を Cursor.time(true) で計算し、ヘルパーアプリ
/// (audio-sync-helper, 127.0.0.1:9873)の音源をその位置へシークしてから
/// cmd("play") と音源再生を同時発火する。API 契約は PLAN.md を参照。
///
/// 制約: MuseScore 本体のスペースキー再生は検知できないため、
/// 同期再生は必ずこのプラグインのボタンから行うこと。
MuseScore {
    id: root
    title: "Audio Sync"
    // MuseScore のプラグインマネージャーに出る説明。onRun より前に評価されるため
    // _t() を通しても INI の上書きが効かず、**意図的に英語固定**にしている
    // (日本語環境でもここだけ英語になるが、訳し忘れではない)。
    description: "Play an audio file in sync with the score, from any measure"
    version: "0.4.0"
    pluginType: "dialog"
    width: 560
    height: 300

    // ── ローカライズ ──────────────────────────────────────────────────────
    //
    // **英語が基準**。日本語ロケールのときだけ対応表で差し替える。
    // 未知のロケールには英語が出る(利用者の大半は英語圏のため)。
    //
    // qsTr() + .qm は使えない。プラグインは musescore.org から **.qml 単体で**
    // ダウンロードされるため、翻訳ファイルを同梱して配れないため。
    // そこで実行時に Qt.locale() を見て JS の対応表から引く方式にしている。
    //
    // 文字列の追加は `_t("English text")` を呼び、`_ja` に訳を足すだけでよい
    // (訳が無ければ英語がそのまま出る)。プレースホルダは `.arg()` を使う。
    //
    // 言語は既定で `Qt.locale()` から判定するが、MuseScore が何を返すかは環境依存の
    // ため、INI の `language`(例: "ja" / "en")で上書きできるようにしてある。
    property string _lang: Qt.locale().name.substring(0, 2)

    /// 対応している言語コード。INI の値はこれと突き合わせて検証する。
    readonly property var _supportedLangs: ["en", "ja"]

    /// INI に `language` が設定されていれば自動判定より優先する。
    /// 未対応の値(`japanese` 等)は黙って無視せず、ログに残して自動判定へ戻す。
    function _initLanguage() {
        var forced = _cfgGet("language", "")
        var note = ""
        if (forced !== "") {
            if (_supportedLangs.indexOf(forced) >= 0) {
                _lang = forced
                note = " (forced by ini)"
            } else {
                note = " (ini language=\"" + forced + "\" is not supported; using "
                     + _supportedLangs.join("/") + ")"
            }
        }
        console.log("[AudioSync] locale=" + Qt.locale().name + " lang=" + _lang + note)
    }

    readonly property var _ja: ({
        "Choose audio…": "音源を選択…",
        "Change…": "変更…",
        "Launch helper": "ヘルパー起動",
        "No audio file": "音源未設定",
        "▶ Play from selection": "▶ 選択位置から同期再生",
        "⏸ Pause": "⏸ 一時停止",
        "⏹ Stop": "⏹ 停止",
        "Anchor": "アンカー",
        "ms (where 0 ms of the score sits in the audio)": "ms（譜面の 0ms = 音源のどの位置か）",
        "Volume": "音量",
        "Choose an audio file to sync": "同期する音源を選択",
        "No audio file selected": "音源が未設定です",
        "Always start playback from ▶ above. The plugin cannot follow the space bar.":
            "※ 同期再生は必ずこのパネルの ▶ から。本体のスペースキー再生には追従できません",
        "helper not connected": "ヘルパー未接続",
        "Could not load the audio file: %1": "音源のロードに失敗しました: %1",
        "Could not seek to %1 ms: %2": "%1ms へのシークに失敗しました: %2",
        "%1 (in sync from %2 ms)": "%1（%2ms から同期再生）",
        "%1 (score starts %2 ms early)": "%1（譜面先行 %2ms で同期再生）",
        "The helper is not running. Please launch audio-sync-helper.app.":
            "ヘルパーが起動していません。audio-sync-helper.app を起動してください",
        "Launching the helper…": "ヘルパーを起動しています…",
        "The helper rejected the request (%1). Restart MuseScore to reload the plugin — if that does not help, the helper app may be out of date.":
            "ヘルパーにリクエストを拒否されました（%1）。MuseScore を再起動してプラグインを読み直してください（直らない場合はヘルパーが古い可能性があります）",
    })

    /// 英語の原文を渡すと、ロケールに応じた訳を返す(未登録なら原文をそのまま返す)。
    function _t(text) {
        if (_lang === "ja" && _ja[text] !== undefined) return _ja[text]
        return text
    }

    // ── 定数 ──────────────────────────────────────────────────────────────
    property string helperBase: "http://127.0.0.1:9873"
    // ヘルパーが必須とする識別ヘッダ(HelperHTTPServer.clientHeaderName と対)
    property string clientHeaderName: "X-AudioSync-Client"
    property string clientHeaderValue: "musescore-plugin"
    // ヘルパーの状態ポーリング間隔(ms)
    property int pollIntervalMs: 500
    // アンカーオフセットの調整範囲(±60秒)と刻み(10ms)
    property int anchorRangeMs: 60000
    property int anchorStepMs: 10

    // ── 実行時状態 ────────────────────────────────────────────────────────
    property bool helperConnected: false
    // ヘルパーは応答しているが受け入れ条件で弾かれている(未接続とは区別する)
    property bool helperRejected: false
    property string rejectionText: ""
    property string helperState: "stopped"   // ヘルパー側: stopped | playing | paused
    property string playState: "stopped"     // プラグイン側トランスポート状態
    property int audioPosMs: 0
    property int audioDurMs: 0
    property string filePath: ""
    property string fileName: ""
    property string statusText: ""
    property string currentScoreKey: ""
    property var fileDialog: null
    property bool helperLaunchTried: false
    // 同期再生開始時に記録する譜面の終端時刻とアンカー(譜面終了の推定に使う)
    property int scoreEndMs: 0
    property int syncAnchorMs: 0
    // ヘルパー未接続時のステータス文字色
    property string warnColor: "#c07000"

    // ── 設定の永続化(INI。スコアごとの音源パスとアンカーを保持)──────────
    property var _cfg: null

    function _initSettings() {
        var iniPath = Qt.resolvedUrl("audio-sync.ini").toString().replace(/^file:\/\//, "")
        var body =
            'fileName: "' + iniPath + '"\n' +
            'property string scoreDataMap: "{}"\n' +   // {scoreKey: {path, anchorMs}}
            'property real   volume: 1.0\n' +
            'property string helperAppPath: ""\n' +
            'property string language: ""\n'   // "" = ロケールから自動判定。"ja"/"en" で固定
        try {
            _cfg = Qt.createQmlObject('import QtCore\nSettings {\n' + body + '}', root, "cfg")
        } catch (e) {
            try {
                _cfg = Qt.createQmlObject('import Qt.labs.settings\nSettings {\n' + body + '}', root, "cfg")
            } catch (e2) {
                console.log("[AudioSync] Settings unavailable: " + e2)
            }
        }
    }

    function _cfgGet(key, def) {
        if (_cfg) {
            var v = _cfg[key]
            if (v !== undefined && v !== null) return v
        }
        return def
    }
    function _cfgSet(key, val) {
        if (_cfg) _cfg[key] = val
    }

    function scoreKey() {
        if (!curScore) return ""
        var p = curScore.path || ""
        return p !== "" ? p : (curScore.scoreName || "")
    }

    /// このスコア用の保存データ {path, anchorMs} を返す
    function scoreData() {
        var key = scoreKey()
        if (key === "") return {}
        try {
            return JSON.parse(_cfgGet("scoreDataMap", "{}"))[key] || {}
        } catch (e) {
            return {}
        }
    }

    function saveScoreData(patch) {
        var key = scoreKey()
        if (key === "") return
        var map
        try { map = JSON.parse(_cfgGet("scoreDataMap", "{}")) } catch (e) { map = {} }
        var data = map[key] || {}
        for (var k in patch) data[k] = patch[k]
        map[key] = data
        _cfgSet("scoreDataMap", JSON.stringify(map))
    }

    /// スコア切り替え時に、そのスコアに紐づく音源とアンカーを復元する
    function loadForScore() {
        currentScoreKey = scoreKey()
        var data = scoreData()
        anchorSpin.value = data.anchorMs || 0
        if (data.path) {
            loadAudio(data.path)
        } else {
            filePath = ""
            fileName = ""
            statusText = _t("No audio file selected")
        }
    }

    // ── HTTP ──────────────────────────────────────────────────────────────
    // cb(ok, json)。ok はヘルパー応答の ok フィールド(接続失敗時は false, json=null)
    //
    // ヘルパーは clientHeader が付いたリクエストしか受け付けない(値は見ない。存在のみ)。
    // ブラウザはクロスオリジンでカスタムヘッダを付けられない(preflight が必要で、
    // ヘルパーは CORS 許可を返さない)ため、これが Web ページからの乗っ取りを防ぐ鍵になる。
    //
    // 403 は「ヘルパーは動いているが受け入れ条件を満たさなかった」であって未接続ではない。
    // 未接続(json=null)と区別してユーザーに理由を出さないと、古いプラグインが
    // キャッシュされたまま「ヘルパー未接続」と誤診断されるため、状態を分けて扱う。
    function httpGet(path, cb) {
        var xhr = new XMLHttpRequest()
        xhr.open("GET", helperBase + path, true)
        xhr.setRequestHeader(clientHeaderName, clientHeaderValue)
        xhr.timeout = 1500
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4) return
            var obj = null
            // 200 以外(400/403)もボディに {ok:false, error} が入っているのでパースする
            if (xhr.status >= 200 && xhr.status < 500) {
                try { obj = JSON.parse(xhr.responseText) } catch (e) {}
            }
            if (xhr.status === 403 || xhr.status === 400) {
                root.helperRejected = true
                root.rejectionText = (obj && obj.error) ? obj.error : ("HTTP " + xhr.status)
            } else {
                // 200 でも接続失敗(status=0)でも拒否状態は解除する。
                // 解除しないと、拒否されたままヘルパーを終了したときに 🟠 のまま
                // 「起動」ボタンも出ない状態で詰む
                if (root.helperRejected) root.statusText = ""
                root.helperRejected = false
                root.rejectionText = ""
            }
            if (cb) cb(obj !== null && obj.ok === true, obj)
        }
        xhr.send()
    }

    /// ヘルパーに弾かれているときの案内文(未接続とは別物)
    function rejectionHint() {
        return _t("The helper rejected the request (%1). Restart MuseScore to reload the plugin — if that does not help, the helper app may be out of date.")
            .arg(rejectionText)
    }

    function applyStatus(obj) {
        helperConnected = true
        helperState = obj.state
        audioPosMs = obj.positionMs
        audioDurMs = obj.durationMs
    }

    // ── 選択位置の演奏時刻 ────────────────────────────────────────────────
    /// 選択要素から親を辿って Segment の tick を得る(単音選択用フォールバック)
    function elementTick(el) {
        var e = el
        var depth = 0
        while (e && depth < 10) {
            try {
                if (e.tick !== undefined && e.tick !== null) return e.tick
            } catch (err) {}
            e = e.parent
            depth++
        }
        return -1
    }

    /// 選択位置の演奏時刻(ms)を返す。選択がなければ -1。
    /// リピートを含む演奏順の時刻(time(true))を使う。
    function selectionStartMs() {
        if (!curScore) return -1
        try {
            var sel = curScore.selection
            if (sel && sel.isRange) {
                var c = curScore.newCursor()
                c.rewind(1)   // SELECTION_START
                return c.time(true)
            }
            if (sel && sel.elements && sel.elements.length > 0) {
                var t = elementTick(sel.elements[0])
                if (t >= 0) {
                    var c2 = curScore.newCursor()
                    c2.rewindToTick(t)
                    return c2.time(true)
                }
            }
        } catch (e) {
            console.log("[AudioSync] selectionStartMs failed: " + e)
        }
        return -1
    }

    // ── トランスポート ────────────────────────────────────────────────────
    function loadAudio(path) {
        httpGet("/load?path=" + encodeURIComponent(path), function (ok, obj) {
            if (ok) {
                filePath = path
                fileName = path.split("/").pop()
                statusText = fileName
                applyStatus(obj)
                saveScoreData({ path: path })
                httpGet("/volume?value=" + _cfgGet("volume", 1.0), null)
            } else {
                statusText = _t("Could not load the audio file: %1")
                    .arg(obj && obj.error ? obj.error : _t("helper not connected"))
            }
        })
    }

    /// 譜面の演奏時間(ms)。取得できなければ 0。
    /// 注意: lastSegment(終止線)へ rewindToTick したカーソルの time() は
    /// ネイティブ層でクラッシュするため使用禁止。Score.duration(秒)を使う。
    function computeScoreEndMs() {
        try {
            return (curScore.duration || 0) * 1000
        } catch (e) {
            return 0
        }
    }

    /// 選択位置(なければ先頭)から譜面と音源を同期再生する。
    /// アンカーが負で音源側の開始位置が 0 より手前になる場合は、
    /// 音源の発火を |target| ms 遅らせて譜面を先行させる(stagger)。
    function transportPlay() {
        if (playState === "paused") {
            // 両者とも一時停止位置からの再開
            cmd("play")
            httpGet("/play", null)
            playState = "playing"
            return
        }
        if (filePath === "") {
            statusText = _t("No audio file selected")
            return
        }

        var scoreMs = selectionStartMs()
        if (scoreMs < 0) {
            // 選択なし: 譜面を先頭に戻して 0ms から
            cmd("rewind")
            scoreMs = 0
        }
        scoreEndMs = computeScoreEndMs()
        syncAnchorMs = anchorSpin.value

        var target = Math.round(scoreMs + anchorSpin.value)
        var staggerMs = 0
        if (target < 0) {
            staggerMs = -target
            target = 0
        }

        httpGet("/seek?ms=" + target, function (ok, obj) {
            if (!ok) {
                statusText = _t("Could not seek to %1 ms: %2")
                    .arg(target)
                    .arg(obj && obj.error ? obj.error : _t("helper not connected"))
                return
            }
            // シーク完了後、譜面と音源をできるだけ近いタイミングで発火する
            cmd("play")
            if (staggerMs > 0) {
                staggerTimer.interval = staggerMs
                staggerTimer.restart()
                statusText = _t("%1 (score starts %2 ms early)").arg(fileName).arg(staggerMs)
            } else {
                httpGet("/play", null)
                statusText = _t("%1 (in sync from %2 ms)").arg(fileName).arg(Math.round(scoreMs))
            }
            playState = "playing"
        })
    }

    function transportPause() {
        staggerTimer.stop()
        // cmd("play") はトグルのため、譜面がすでに末尾まで達している場合に送ると
        // 再生を新規開始してしまう。音源位置から譜面位置を推定して超過していれば送らない。
        // scoreEndMs は秒精度(Score.duration 由来)のため 1 秒のマージンを取る。
        var estScoreMs = audioPosMs - syncAnchorMs
        if (scoreEndMs <= 0 || estScoreMs <= scoreEndMs + 1000) {
            cmd("play")
        }
        httpGet("/pause", null)
        playState = "paused"
    }

    function transportStop() {
        staggerTimer.stop()
        cmd("stop")
        httpGet("/stop", null)
        playState = "stopped"
    }

    // ── ヘルパー起動 ──────────────────────────────────────────────────────
    function tryLaunchHelper() {
        var app = _cfgGet("helperAppPath", "")
        if (app === "") {
            statusText = _t("The helper is not running. Please launch audio-sync-helper.app.")
            return
        }
        Qt.openUrlExternally("file://" + app)
        helperLaunchTried = true
        statusText = _t("Launching the helper…")
    }

    // ── ライフサイクル ────────────────────────────────────────────────────
    onRun: {
        _initSettings()
        _initLanguage()

        try {
            // 訳文を QML ソースへ文字列連結で埋め込まないこと。`"` や `\` を含む訳文が
            // 来るとパースに失敗し、例外は下で握り潰されて fileDialog が null のまま
            // になる(=「音源を選択…」が無反応になる)。タイトルは生成後に代入する。
            var dlg = Qt.createQmlObject(
                'import Qt.labs.platform; FileDialog {' +
                '  nameFilters: ["Audio files (*.mp3 *.wav *.ogg *.flac *.m4a)", "All files (*)"];' +
                '}',
                root, "fileDialog"
            )
            // 注意: macOS のネイティブパネル(NSOpenPanel)はタイトルを表示しないため、
            // この文言は実際には画面に出ない。他プラットフォーム向けに残してある。
            dlg.title = _t("Choose an audio file to sync")
            dlg.accepted.connect(function () {
                var path = dlg.file.toString().replace(/^file:\/\//, "")
                loadAudio(decodeURIComponent(path))
            })
            fileDialog = dlg
        } catch (e) {
            console.log("[AudioSync] FileDialog unavailable: " + e)
        }

        httpGet("/status", function (ok, obj) {
            if (ok) {
                applyStatus(obj)
                loadForScore()
            } else if (helperRejected) {
                // ヘルパーは動いている。起動を試みても無意味なので案内だけ出す
                statusText = rejectionHint()
            } else {
                tryLaunchHelper()
            }
        })
    }

    Component.onDestruction: {
        // プラグインを閉じたら音源側も止める(譜面はユーザー操作に任せる)
        httpGet("/stop", null)
    }

    // 注意: Phase 0 の検証では MuseScore 4.7.3 でこのハンドラは一切発火しなかった
    // (スコア切り替え検知は実質機能しない。既知の制限として PLAN.md に記載)。
    // 将来のバージョンで発火するようになった場合に備えて残している。
    onScoreStateChanged: {
        if (scoreKey() !== currentScoreKey) {
            transportStop()
            loadForScore()
        }
    }

    // 負アンカー時の音源発火遅延(譜面先行 stagger)用タイマー
    Timer {
        id: staggerTimer
        repeat: false
        onTriggered: root.httpGet("/play", null)
    }

    // ヘルパーの状態ポーリング(接続監視 + 再生位置表示)
    Timer {
        interval: root.pollIntervalMs
        repeat: true
        running: true
        onTriggered: {
            root.httpGet("/status", function (ok, obj) {
                if (ok) {
                    root.applyStatus(obj)
                    if (root.helperLaunchTried) {
                        root.helperLaunchTried = false
                        root.loadForScore()
                    }
                    // 音源が末尾まで再生し終えたらプラグイン側も停止扱いにする
                    if (root.playState === "playing" && obj.state === "stopped") {
                        root.playState = "stopped"
                    }
                } else {
                    root.helperConnected = false
                    if (root.helperRejected) {
                        root.statusText = root.rejectionHint()
                    }
                }
            })
        }
    }

    SystemPalette { id: pal; colorGroup: SystemPalette.Active }

    // ── UI ────────────────────────────────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        color: pal.window

        Column {
            anchors { fill: parent; margins: 12 }
            spacing: 8

            // 接続状態 + 音源ファイル
            Row {
                width: parent.width
                spacing: 8

                Text {
                    // 🟠 = ヘルパーは応答しているが受け入れ条件で弾かれている
                    text: root.helperConnected ? "🟢" : (root.helperRejected ? "🟠" : "🔴")
                    font.pixelSize: 12
                    anchors.verticalCenter: parent.verticalCenter
                }
                Button {
                    id: loadBtn
                    text: root.fileName !== "" ? root._t("Change…") : root._t("Choose audio…")
                    implicitHeight: 28
                    enabled: root.helperConnected
                    onClicked: if (root.fileDialog) root.fileDialog.open()
                }
                Button {
                    text: root._t("Launch helper")
                    implicitHeight: 28
                    // 弾かれている場合はヘルパーが動いているので起動ボタンは出さない
                    visible: !root.helperConnected && !root.helperRejected
                    onClicked: root.tryLaunchHelper()
                }
                Text {
                    text: root.fileName !== "" ? root.fileName : root._t("No audio file")
                    color: root.fileName !== "" ? pal.text : pal.mid
                    font.pixelSize: 12
                    elide: Text.ElideMiddle
                    width: parent.width - 140
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // トランスポート
            Row {
                spacing: 6

                Button {
                    text: root.playState === "playing" ? root._t("⏸ Pause") : root._t("▶ Play from selection")
                    implicitHeight: 32
                    enabled: root.helperConnected && root.filePath !== ""
                    onClicked: root.playState === "playing" ? root.transportPause() : root.transportPlay()
                }
                Button {
                    text: root._t("⏹ Stop")
                    implicitWidth: 70
                    implicitHeight: 32
                    enabled: root.helperConnected
                    onClicked: root.transportStop()
                }
            }

            // 音源の再生位置(表示 + 停止中のみ手動シーク可)
            Row {
                width: parent.width
                spacing: 6

                Slider {
                    id: posSlider
                    from: 0
                    to: Math.max(1, root.audioDurMs)
                    value: posSlider.pressed ? posSlider.value : root.audioPosMs
                    enabled: root.helperConnected && root.audioDurMs > 0 && root.playState !== "playing"
                    width: parent.width - posLabel.width - 6
                    implicitHeight: 22
                    onMoved: root.httpGet("/seek?ms=" + Math.round(posSlider.value), null)
                }
                Text {
                    id: posLabel
                    text: root._fmt(root.audioPosMs) + " / " + root._fmt(root.audioDurMs)
                    color: pal.text
                    font.pixelSize: 11
                    width: 84
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // アンカーオフセット + 音量
            Row {
                spacing: 16

                Row {
                    spacing: 4
                    Text {
                        text: root._t("Anchor")
                        color: pal.text
                        font.pixelSize: 12
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    SpinBox {
                        id: anchorSpin
                        from: -root.anchorRangeMs
                        to: root.anchorRangeMs
                        stepSize: root.anchorStepMs
                        editable: true
                        implicitWidth: 110
                        implicitHeight: 28
                        onValueModified: root.saveScoreData({ anchorMs: value })
                        textFromValue: function (v) { return (v >= 0 ? "+" : "") + v }
                        valueFromText: function (t) { return parseInt(t) || 0 }
                    }
                    Text {
                        text: root._t("ms (where 0 ms of the score sits in the audio)")
                        color: pal.mid
                        font.pixelSize: 11
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Row {
                    spacing: 4
                    Text {
                        text: root._t("Volume")
                        color: pal.text
                        font.pixelSize: 12
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Slider {
                        id: volSlider
                        from: 0.0
                        to: 1.0
                        value: root._cfg ? root._cfg.volume : 1.0
                        implicitWidth: 100
                        implicitHeight: 28
                        onMoved: {
                            root._cfgSet("volume", value)
                            root.httpGet("/volume?value=" + value, null)
                        }
                    }
                }
            }

            // ステータス行(拒否の案内は1行に収まらないため折り返す)
            Text {
                width: parent.width
                text: root.statusText
                color: root.helperConnected ? pal.mid : root.warnColor
                font.pixelSize: 11
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
            }

            // 使い方メモ
            Text {
                width: parent.width
                text: root._t("Always start playback from ▶ above. The plugin cannot follow the space bar.")
                color: pal.mid
                font.pixelSize: 10
                wrapMode: Text.Wrap
            }
        }
    }

    function _fmt(ms) {
        var s = Math.floor(ms / 1000)
        return Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2)
    }
}
