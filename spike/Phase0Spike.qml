import MuseScore
import QtQuick
import QtQuick.Controls

// Phase 0 スパイク: PLAN.md の前提検証用（使い捨て）
// 検証項目:
//   1. localhost への XMLHttpRequest が通るか
//   2. 選択位置から Cursor.time() / time(true) / tempo が取れるか
//   3. cmd("play") が選択位置から再生されるか・呼び出しレイテンシ
//   4. dialog + Timer ポーリングが動くか（接続状態表示で兼ねる）
//   5. onScoreStateChanged がいつ発火するか（本体再生の検知可否）
MuseScore {
    id: root
    title: "Phase0 Spike"
    description: "musescore-audio-sync Phase 0 検証"
    version: "0.1.0"
    pluginType: "dialog"
    width: 640
    height: 480

    property string serverBase: "http://127.0.0.1:9873"
    property bool serverConnected: false
    property int stateChangeCount: 0

    // ── ログ ──────────────────────────────────────────────────────────────
    function now() { return Date.now() }
    function ts() {
        var d = new Date()
        function p(n, w) { return ("00" + n).slice(-w) }
        return p(d.getHours(),2) + ":" + p(d.getMinutes(),2) + ":" + p(d.getSeconds(),2) + "." + p(d.getMilliseconds(),3)
    }
    function log(msg) {
        logArea.text += "[" + ts() + "] " + msg + "\n"
        logFlick.contentY = Math.max(0, logArea.height - logFlick.height)
    }

    // ── HTTP ──────────────────────────────────────────────────────────────
    // cb(ok, json, rttMs)
    function httpGet(path, cb) {
        var xhr = new XMLHttpRequest()
        var t0 = now()
        xhr.open("GET", serverBase + path, true)
        xhr.timeout = 1500
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4) return
            var rtt = now() - t0
            var obj = null
            if (xhr.status === 200) {
                try { obj = JSON.parse(xhr.responseText) } catch (e) {}
            }
            if (cb) cb(xhr.status === 200, obj, rtt)
        }
        xhr.send()
    }

    // ── 検証 1: XHR ──────────────────────────────────────────────────────
    function testXhr() {
        log("XHR テスト: GET " + serverBase + "/ping")
        httpGet("/ping", function (ok, obj, rtt) {
            if (ok) log("  → OK 往復 " + rtt + "ms / サーバ時刻 " + obj.serverTimeMs)
            else    log("  → 失敗（サーバ未起動? status不明）")
        })
    }

    // ── 検証 2: 選択位置の時刻 ───────────────────────────────────────────
    // 単一要素選択では rewind(SELECTION_START) が tick=0 になる疑いがあるため、
    // 選択要素の親を辿って Segment の tick を直接読むフォールバックも試す。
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

    function testSelectionTime() {
        if (!curScore) { log("curScore が null"); return }
        try {
            var sel = curScore.selection
            var n = sel && sel.elements ? sel.elements.length : 0
            log("選択要素数: " + n + (sel && sel.isRange !== undefined ? " / isRange=" + sel.isRange : ""))

            if (n > 0) {
                var el = sel.elements[0]
                var et = elementTick(el)
                log("  先頭要素: " + (el.name || el.type || "?") + " / 親辿り tick=" + et)
                if (et >= 0) {
                    var c2 = curScore.newCursor()
                    c2.rewindToTick(et)
                    log("  rewindToTick(" + et + "): time()=" + c2.time().toFixed(1) + " ms")
                }
            }

            var cur = curScore.newCursor()
            cur.rewind(1)   // 1 = SELECTION_START
            log("rewind(SELECTION_START): tick=" + cur.tick)
            try {
                log("  time()          = " + cur.time().toFixed(1) + " ms")
                log("  time(true)      = " + cur.time(true).toFixed(1) + " ms（リピート込み）")
            } catch (e) {
                log("  time() エラー: " + e)
            }
            try { log("  tempo           = " + (cur.tempo * 60).toFixed(1) + " BPM相当 (raw=" + cur.tempo.toFixed(4) + ")") }
            catch (e) { log("  tempo エラー: " + e) }
        } catch (e) {
            log("選択取得エラー: " + e)
        }
    }

    // ── 検証 3: cmd("play") 発火タイミング ───────────────────────────────
    function testPlay() {
        log("cmd(play) 発火テスト（サーバログにも before/after が記録される）")
        httpGet("/mark?e=before_play", null)
        var t0 = now()
        cmd("play")
        var t1 = now()
        httpGet("/mark?e=after_play", null)
        log("  cmd(\"play\") 呼び出し所要: " + (t1 - t0) + " ms")
        log("  ★ 再生が『選択位置から』始まったか目視確認してください")
    }

    // ── 検証 4: play + クリック音（体感レイテンシ）──────────────────────
    function testPlayWithClick() {
        log("クリック音と同時に cmd(play) 発火 → 音のズレを耳で確認")
        httpGet("/click", null)
        cmd("play")
    }

    onRun: {
        log("Phase0 Spike 起動 / MuseScore " + (mscoreVersion !== undefined ? mscoreVersion : "?"))
        log("スコア: " + (curScore ? (curScore.scoreName || curScore.path || "(無題)") : "なし"))
        testXhr()
    }

    // 検証 5: 本体側の再生操作が検知できるか。スペースキー再生の前後で
    // このハンドラが発火するか（回数がログに出る）を観察する。
    onScoreStateChanged: {
        stateChangeCount++
        log("onScoreStateChanged 発火 (#" + stateChangeCount + ")")
    }

    // dialog + Timer ポーリングの動作確認（検証4を兼ねる）
    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: {
            httpGet("/ping", function (ok) {
                if (ok !== root.serverConnected) {
                    root.serverConnected = ok
                    root.log("サーバ接続状態: " + (ok ? "接続" : "切断") + "（Timer ポーリング動作中）")
                }
            })
        }
    }

    SystemPalette { id: pal; colorGroup: SystemPalette.Active }

    Rectangle {
        anchors.fill: parent
        color: pal.window

        Column {
            anchors { fill: parent; margins: 10 }
            spacing: 8

            Row {
                spacing: 6
                Button { text: "1. XHR"; onClicked: root.testXhr() }
                Button { text: "2. 選択位置の時刻"; onClicked: root.testSelectionTime() }
                Button { text: "3. cmd(play)"; onClicked: root.testPlay() }
                Button { text: "4. play+クリック音"; onClicked: root.testPlayWithClick() }
                Button { text: "停止"; onClicked: cmd("stop") }
            }

            Text {
                text: "サーバ: " + (root.serverConnected ? "🟢 接続" : "🔴 未接続") + "  (" + root.serverBase + ")"
                color: pal.text
                font.pixelSize: 12
            }

            Flickable {
                id: logFlick
                width: parent.width
                height: parent.height - 80
                contentHeight: logArea.height
                clip: true

                TextArea {
                    id: logArea
                    width: logFlick.width
                    readOnly: true
                    wrapMode: TextArea.Wrap
                    font.family: "Menlo"
                    font.pixelSize: 11
                    background: Rectangle { color: pal.base }
                }
            }
        }
    }
}
