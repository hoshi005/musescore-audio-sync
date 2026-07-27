import Foundation
import Testing

@testable import audio_sync_helper

/// リクエストの受け入れ条件（`rejectionReason(for:)`）のテスト。
///
/// ここは Web ページからの乗っ取りを防ぐ最後の砦で、壊れても通常利用では気付けない
/// （プラグインからは今までどおり動いてしまう）。契約は PLAN.md
/// 「リクエストの受け入れ条件」を参照。
@MainActor
struct RequestAcceptanceTests {

    /// テスト用のリクエストを組み立てる。既定は「プラグインからの正規リクエスト」。
    private static func request(
        method: String = "GET",
        target: String = "/status",
        headers: [String: String] = [:]
    ) -> HelperHTTPServer.Request {
        var allHeaders = [
            "host": "127.0.0.1:9873",
            HelperHTTPServer.clientHeaderName: "musescore-plugin",
        ]
        for (name, value) in headers { allHeaders[name] = value }
        return HelperHTTPServer.Request(method: method, target: target, headers: allHeaders)
    }

    @Test("プラグインからの正規リクエストは受け入れる")
    func acceptsPluginRequest() {
        #expect(HelperHTTPServer.rejectionReason(for: Self.request()) == nil)
    }

    // MARK: - Host 検証（DNS リバインディング対策）

    @Test("受け入れる Host", arguments: ["127.0.0.1:9873", "localhost:9873", "LOCALHOST:9873"])
    func acceptsAllowedHost(_ host: String) {
        let request = Self.request(headers: ["host": host])
        #expect(HelperHTTPServer.rejectionReason(for: request) == nil)
    }

    /// 攻撃者のドメインを 127.0.0.1 に解決させると、ブラウザからは同一オリジンに見えて
    /// CORS が効かなくなる。そのときに残る差異が Host ヘッダなので、ここが防波堤になる。
    @Test("拒否する Host", arguments: [
        "evil.example",
        "evil.example:9873",
        "127.0.0.1",          // ポートなし
        "127.0.0.1:9874",     // 別ポート
        "192.168.1.10:9873",  // LAN 側 IP
    ])
    func rejectsUnexpectedHost(_ host: String) {
        let request = Self.request(headers: ["host": host])
        #expect(HelperHTTPServer.rejectionReason(for: request) == "unexpected Host header")
    }

    @Test("Host ヘッダがなければ拒否する")
    func rejectsMissingHost() {
        let request = HelperHTTPServer.Request(
            method: "GET",
            target: "/status",
            headers: [HelperHTTPServer.clientHeaderName: "musescore-plugin"]
        )
        #expect(HelperHTTPServer.rejectionReason(for: request) == "unexpected Host header")
    }

    // MARK: - ブラウザ由来ヘッダの拒否

    /// `<img>` や `<form>` はカスタムヘッダを付けられない代わりに、これらのヘッダが付く。
    @Test("ブラウザ由来を示すヘッダがあれば拒否する", arguments: [
        "origin",
        "referer",
        "sec-fetch-site",
        "sec-fetch-mode",
        "sec-fetch-dest",
        "sec-fetch-user",
    ])
    func rejectsBrowserOriginatedRequest(_ headerName: String) {
        let request = Self.request(headers: [headerName: "https://evil.example"])
        #expect(
            HelperHTTPServer.rejectionReason(for: request)
                == "browser-originated request is not allowed"
        )
    }

    @Test("sec- で始まっても sec-fetch- でなければ拒否しない")
    func acceptsUnrelatedSecHeader() {
        let request = Self.request(headers: ["sec-websocket-version": "13"])
        #expect(HelperHTTPServer.rejectionReason(for: request) == nil)
    }

    // MARK: - 識別ヘッダ

    @Test("識別ヘッダがなければ拒否する")
    func rejectsMissingClientHeader() {
        let request = HelperHTTPServer.Request(
            method: "GET",
            target: "/status",
            headers: ["host": "127.0.0.1:9873"]
        )
        #expect(
            HelperHTTPServer.rejectionReason(for: request)
                == "missing \(HelperHTTPServer.clientHeaderName) header"
        )
    }

    /// 契約として「値は見ない。存在のみ」を固定する。防御力はカスタムヘッダを
    /// 付けられること自体に由来し、値の秘匿性には由来しないため（PLAN.md 参照）。
    /// 別実装が任意の値を送っても弾かれないことを保証する。
    @Test("識別ヘッダの値は問わない", arguments: ["", "musescore-plugin", "anything", "1"])
    func ignoresClientHeaderValue(_ value: String) {
        let request = Self.request(headers: [HelperHTTPServer.clientHeaderName: value])
        #expect(HelperHTTPServer.rejectionReason(for: request) == nil)
    }

    // MARK: - 判定順序

    @Test("Host 不正とブラウザ由来が重なったら Host を先に報告する")
    func reportsHostRejectionFirst() {
        let request = Self.request(headers: ["host": "evil.example", "origin": "https://evil.example"])
        #expect(HelperHTTPServer.rejectionReason(for: request) == "unexpected Host header")
    }
}

/// リクエストの解析（`parseRequest(_:)`）のテスト。
@MainActor
struct RequestParsingTests {

    private static func data(_ raw: String) -> Data {
        Data(raw.utf8)
    }

    @Test("リクエストラインとヘッダを分解する")
    func parsesRequestLineAndHeaders() throws {
        let raw = """
            GET /seek?ms=1500 HTTP/1.1\r
            Host: 127.0.0.1:9873\r
            X-AudioSync-Client: musescore-plugin\r
            \r

            """
        let request = try #require(HelperHTTPServer.parseRequest(Self.data(raw)))

        #expect(request.method == "GET")
        #expect(request.target == "/seek?ms=1500")
        // ヘッダ名は小文字化して格納する
        #expect(request.headers["x-audiosync-client"] == "musescore-plugin")
        #expect(request.headers["X-AudioSync-Client"] == nil)
    }

    /// `Host` の値自体がコロンを含むため、最初のコロンだけで区切る必要がある。
    @Test("値に含まれるコロンで区切らない")
    func splitsOnFirstColonOnly() throws {
        let raw = "GET /status HTTP/1.1\r\nHost: 127.0.0.1:9873\r\n\r\n"
        let request = try #require(HelperHTTPServer.parseRequest(Self.data(raw)))
        #expect(request.headers["host"] == "127.0.0.1:9873")
    }

    @Test("ヘッダ終端より後ろは読まない")
    func stopsAtHeaderTerminator() throws {
        let raw = "GET /status HTTP/1.1\r\nHost: 127.0.0.1:9873\r\n\r\nOrigin: https://evil.example\r\n"
        let request = try #require(HelperHTTPServer.parseRequest(Self.data(raw)))
        // ボディに紛れ込ませたヘッダは無視される（＝受け入れ条件をすり抜けさせない）
        #expect(request.headers["origin"] == nil)
    }

    @Test("GET 以外のメソッドもそのまま返す（判定は呼び出し側）")
    func keepsMethodAsIs() throws {
        let raw = "POST /load HTTP/1.1\r\nHost: 127.0.0.1:9873\r\n\r\n"
        let request = try #require(HelperHTTPServer.parseRequest(Self.data(raw)))
        #expect(request.method == "POST")
    }

    @Test("壊れたリクエストは nil を返す", arguments: [
        "",                              // 空
        "GET\r\n\r\n",                   // ターゲットがない
        "\r\n\r\n",                      // リクエストラインがない
    ])
    func returnsNilForMalformedRequest(_ raw: String) {
        #expect(HelperHTTPServer.parseRequest(Self.data(raw)) == nil)
    }

    @Test("UTF-8 として解釈できないバイト列は nil を返す")
    func returnsNilForInvalidUTF8() {
        var raw = Data("GET /status HTTP/1.1\r\nHost: ".utf8)
        raw.append(contentsOf: [0xFF, 0xFE])
        raw.append(Data("\r\n\r\n".utf8))
        #expect(HelperHTTPServer.parseRequest(raw) == nil)
    }

    @Test("コロンのない行は無視する")
    func skipsLinesWithoutColon() throws {
        let raw = "GET /status HTTP/1.1\r\nHost: 127.0.0.1:9873\r\ngarbage\r\n\r\n"
        let request = try #require(HelperHTTPServer.parseRequest(Self.data(raw)))
        #expect(request.headers.count == 1)
        #expect(request.headers["host"] == "127.0.0.1:9873")
    }
}

/// レスポンスのステータス行。契約は PLAN.md「ステータスコードの使い分け」を参照。
@MainActor
struct StatusLineTests {

    @Test("ステータス行の文字列")
    func statusLines() {
        #expect(HelperHTTPServer.Status.ok.line == "200 OK")
        #expect(HelperHTTPServer.Status.badRequest.line == "400 Bad Request")
        #expect(HelperHTTPServer.Status.forbidden.line == "403 Forbidden")
    }
}
