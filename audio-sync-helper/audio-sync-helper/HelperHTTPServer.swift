import Foundation
import Network
import Observation

/// 127.0.0.1 のみで待ち受ける極小 HTTP サーバ。
///
/// MuseScore プラグイン(QML の XMLHttpRequest)からの GET リクエストを受け、
/// `AudioController` を操作する。API 契約は PLAN.md「HTTP API 契約」を参照。
/// 全エンドポイントが `/status` と同形の JSON を返す(エラー時は `ok: false` + `error`)。
///
/// ## リクエストの受け入れ条件(Web ページからの乗っ取り防止)
///
/// loopback バインドだけでは、ユーザーが開いた**任意の Web ページの JavaScript**から
/// `http://127.0.0.1:9873/...` を叩けてしまう(ブラウザは loopback 宛のリクエストも送る)。
/// そのため、以下をすべて満たすリクエストだけを処理する。
///
/// 1. `Host` が `127.0.0.1:<port>` / `localhost:<port>` であること
///    → DNS リバインディング(攻撃者ドメインを 127.0.0.1 に向ける手口)を弾く
/// 2. `X-AudioSync-Client` ヘッダが付いていること
///    → ブラウザはクロスオリジンのカスタムヘッダに preflight を要求し、
///      本サーバは CORS 許可を一切返さないため、`fetch` からは成立しない
/// 3. `Origin` / `Referer` / `Sec-Fetch-*` を含まないこと
///    → `<img>` や `<form>` のようなヘッダを付けられない経路を弾く
///
/// レスポンスにも CORS 許可ヘッダを付けないため、仮にリクエストが通ってもブラウザからは
/// 結果を読めない(ファイルの存在有無を探る用途にも使えない)。
///
/// なお同一ユーザー権限で動くローカルプロセスは元より何でもできるため、防御対象は
/// あくまで「ブラウザ経由の外部サイト」である。
@Observable
final class HelperHTTPServer {

    /// 待ち受けポート
    static let port: UInt16 = 9873

    /// 待ち受けアドレス(`start()` のバインド先と対。UI の表示にも使う)
    static let host = "127.0.0.1"

    /// 待ち受け先の表示用文字列
    static var listenAddress: String { "\(host):\(port)" }

    /// プラグインが全リクエストに付与する識別ヘッダ(小文字で比較する)。
    ///
    /// **値は検証しない(存在のみを見る)**。防御力は「クロスオリジンではカスタムヘッダを
    /// 付けられない」ことに由来し、値の秘匿性には由来しないため、値を突き合わせても
    /// 強度は上がらない。別実装でも同じく存在のみをチェックすればよい。
    static let clientHeaderName = "x-audiosync-client"

    /// 受け入れる `Host` ヘッダ
    static let allowedHosts: Set<String> = [listenAddress, "localhost:\(port)"]

    /// ブラウザ由来のリクエストを示すヘッダ(1つでもあれば拒否する)
    private static let browserHeaderNames = ["origin", "referer"]
    private static let browserHeaderPrefix = "sec-fetch-"

    /// リクエストヘッダの最大バイト数(これを超えたら切断する)
    private static let maxHeaderBytes = 65536

    /// 接続を強制的に閉じるまでの秒数。
    /// ヘッダを送りきらない接続(ポートスキャナ等)で受信ループが残り続けるのを防ぐ。
    /// 正常なリクエストは ms オーダーで応答して閉じるため、この期限には掛からない。
    private static let connectionTimeout: TimeInterval = 5

    @ObservationIgnored private let audio: AudioController
    @ObservationIgnored private var listener: NWListener?

    /// リッスン開始に成功しているか(メニューバー表示用)
    private(set) var isRunning = false

    /// 起動失敗・待機失敗の理由(ポート衝突の切り分け用。正常時は nil)
    private(set) var lastError: String?

    /// 直近に拒否したリクエストの理由(設定ミスの切り分け用。正常時は nil)
    private(set) var lastRejection: String?

    init(audio: AudioController) {
        self.audio = audio
    }

    /// リッスンを開始する。ポートが塞がっている場合は `isRunning` が false になり
    /// `lastError` に理由が残る。
    func start() {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: Self.port)!
        )

        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.isRunning = true
                    self?.lastError = nil
                case .failed(let error), .waiting(let error):
                    self?.isRunning = false
                    self?.lastError = error.localizedDescription
                default:
                    self?.isRunning = false
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            isRunning = false
            lastError = error.localizedDescription
        }
    }

    // MARK: - 接続処理

    private func handle(_ connection: NWConnection) {
        // バインド先が loopback なので通常は成立しているが、念のため接続元も確認する
        guard Self.isLoopback(connection.endpoint) else {
            connection.cancel()
            return
        }
        connection.start(queue: .main)
        // 応答後は send 完了時に cancel 済みのため、この cancel は no-op になる
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectionTimeout) {
            connection.cancel()
        }
        receiveRequest(connection, buffer: Data())
    }

    private static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    /// ヘッダ終端(CRLFCRLF)までデータを受信し、リクエストラインを処理する。
    /// GET のみサポートするためボディは読まない。
    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(connection, requestData: buffer)
            } else if isComplete || error != nil || buffer.count > Self.maxHeaderBytes {
                connection.cancel()
            } else {
                self.receiveRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, requestData: Data) {
        let request = Self.parseRequest(requestData)
        let (status, body) = process(request)
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{\"ok\":false}".utf8)

        var response = Self.responseHead(status: status, contentLength: json.count)
        response.append(json)

        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// レスポンスヘッダを組み立てる。
    ///
    /// **CORS 許可ヘッダ(`Access-Control-Allow-Origin` 等)は絶対に付けないこと。**
    /// 付けるとブラウザからレスポンスを読めるようになり、`/load` のエラー有無で
    /// ローカルファイルの存在を探れてしまう(受け入れ条件が全部生きていても穴になる)。
    /// テストで固定しているので、追加するとテストが落ちる。
    static func responseHead(status: Status, contentLength: Int) -> Data {
        var head = Data("HTTP/1.1 \(status.line)\r\n".utf8)
        head.append(Data("Content-Type: application/json\r\n".utf8))
        head.append(Data("Content-Length: \(contentLength)\r\n".utf8))
        head.append(Data("X-Content-Type-Options: nosniff\r\n".utf8))
        head.append(Data("Cache-Control: no-store\r\n".utf8))
        head.append(Data("Connection: close\r\n\r\n".utf8))
        return head
    }

    // MARK: - リクエストの解析

    /// リクエストラインとヘッダ。ヘッダ名は小文字化して格納する。
    struct Request {
        var method: String
        var target: String
        var headers: [String: String]
    }

    /// レスポンスのステータス。エラー内容は従来どおり JSON 側にも載せる。
    enum Status {
        case ok
        case badRequest
        case forbidden

        var line: String {
            switch self {
            case .ok: "200 OK"
            case .badRequest: "400 Bad Request"
            case .forbidden: "403 Forbidden"
            }
        }
    }

    static func parseRequest(_ requestData: Data) -> Request? {
        guard let head = String(data: requestData, encoding: .utf8) else { return nil }

        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }

        let requestLine = lines.removeFirst().components(separatedBy: " ")
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            if line.isEmpty { break }   // ヘッダ終端
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        return Request(method: requestLine[0], target: requestLine[1], headers: headers)
    }

    /// 受け入れられないリクエストの理由を返す(受け入れ可能なら nil)。
    /// 判定条件はクラスのドキュメンテーションコメントを参照。
    static func rejectionReason(for request: Request) -> String? {
        guard let host = request.headers["host"], allowedHosts.contains(host.lowercased()) else {
            return "unexpected Host header"
        }
        for name in request.headers.keys where
            browserHeaderNames.contains(name) || name.hasPrefix(browserHeaderPrefix) {
            return "browser-originated request is not allowed"
        }
        guard request.headers[clientHeaderName] != nil else {
            return "missing \(clientHeaderName) header"
        }
        return nil
    }

    // MARK: - ルーティング

    /// リクエストを処理してステータスとレスポンスボディを返す。
    /// 副作用として、受け入れ条件で弾いた場合は理由を `lastRejection` に記録する。
    ///
    /// ステータスコードの使い分け(API 契約。PLAN.md と揃えること):
    /// - リクエストの形式不正・GET 以外 → `400`
    /// - 受け入れ条件を満たさない → `403`（ボディは最小限）
    /// - 未知のエンドポイント・再生系のエラー → `200` + `{ok: false, error}`
    ///
    /// テスト（`ResponseContractTests`）から呼ぶため internal にしている。
    func process(_ request: Request?) -> (Status, [String: Any]) {
        guard let request else {
            return (.badRequest, Self.minimalErrorBody("malformed request"))
        }
        guard request.method == "GET" else {
            return (.badRequest, Self.minimalErrorBody("unsupported method: \(request.method)"))
        }
        if let reason = Self.rejectionReason(for: request) {
            lastRejection = reason
            return (.forbidden, Self.minimalErrorBody(reason))
        }
        lastRejection = nil

        guard let components = URLComponents(string: request.target) else {
            return (.badRequest, Self.minimalErrorBody("malformed request target"))
        }
        return (.ok, route(path: components.path, queryItems: components.queryItems))
    }

    private func route(path: String, queryItems: [URLQueryItem]?) -> [String: Any] {
        let query: [String: String] = (queryItems ?? [])
            .reduce(into: [:]) { $0[$1.name] = $1.value }

        do {
            switch path {
            case "/status":
                break
            case "/load":
                guard let path = query["path"], !path.isEmpty else {
                    throw HelperError.badRequest("missing 'path'")
                }
                try audio.load(path: path)
            case "/play":
                try audio.play()
            case "/pause":
                try audio.pause()
            case "/stop":
                try audio.stop()
            case "/seek":
                guard let ms = query["ms"].flatMap(Int.init) else {
                    throw HelperError.badRequest("missing or invalid 'ms'")
                }
                try audio.seek(toMs: ms)
            case "/volume":
                guard let value = query["value"].flatMap(Double.init) else {
                    throw HelperError.badRequest("missing or invalid 'value'")
                }
                audio.setVolume(value)
            case "/rate":
                guard let value = query["value"].flatMap(Double.init) else {
                    throw HelperError.badRequest("missing or invalid 'value'")
                }
                audio.setRate(value)
            default:
                return errorBody("unknown endpoint: \(path)")
            }
            return audio.statusDictionary()
        } catch {
            return errorBody(String(describing: error))
        }
    }

    /// 受け入れ前に弾いたリクエスト(400 / 403)用の最小ボディ。
    /// 再生状態を載せないのは、多層防御の一枚が破れたときに音源の絶対パス等を
    /// 渡さないため。プラグインは `error` だけ読めば切り分けできる。
    private static func minimalErrorBody(_ message: String) -> [String: Any] {
        ["ok": false, "error": message]
    }

    private func errorBody(_ message: String) -> [String: Any] {
        var body = audio.statusDictionary()
        body["ok"] = false
        body["error"] = message
        return body
    }
}
