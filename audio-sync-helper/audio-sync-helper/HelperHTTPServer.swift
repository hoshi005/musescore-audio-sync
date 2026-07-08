import Foundation
import Network
import Observation

/// 127.0.0.1 のみで待ち受ける極小 HTTP サーバ。
///
/// MuseScore プラグイン(QML の XMLHttpRequest)からの GET リクエストを受け、
/// `AudioController` を操作する。API 契約は PLAN.md「HTTP API 契約」を参照。
/// 全エンドポイントが `/status` と同形の JSON を返す(エラー時は `ok: false` + `error`)。
@Observable
final class HelperHTTPServer {

    /// 待ち受けポート
    static let port: UInt16 = 9873

    @ObservationIgnored private let audio: AudioController
    @ObservationIgnored private var listener: NWListener?

    /// リッスン開始に成功しているか(メニューバー表示用)
    private(set) var isRunning = false

    /// 起動失敗・待機失敗の理由(ポート衝突の切り分け用。正常時は nil)
    private(set) var lastError: String?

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
        connection.start(queue: .main)
        receiveRequest(connection, buffer: Data())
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
            } else if isComplete || error != nil || buffer.count > 65536 {
                connection.cancel()
            } else {
                self.receiveRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, requestData: Data) {
        let target = Self.parseRequestTarget(requestData)
        let body = route(target: target)
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{\"ok\":false}".utf8)

        var response = Data("HTTP/1.1 200 OK\r\n".utf8)
        response.append(Data("Content-Type: application/json\r\n".utf8))
        response.append(Data("Content-Length: \(json.count)\r\n".utf8))
        response.append(Data("Access-Control-Allow-Origin: *\r\n".utf8))
        response.append(Data("Connection: close\r\n\r\n".utf8))
        response.append(json)

        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// リクエストラインから "/path?query" 部分を取り出す。GET 以外は nil。
    private static func parseRequestTarget(_ requestData: Data) -> String? {
        guard let head = String(data: requestData, encoding: .utf8),
              let requestLine = head.components(separatedBy: "\r\n").first
        else { return nil }

        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        return parts[1]
    }

    // MARK: - ルーティング

    private func route(target: String?) -> [String: Any] {
        guard let target,
              let components = URLComponents(string: target)
        else {
            return errorBody("unsupported request (GET only)")
        }

        let query: [String: String] = (components.queryItems ?? [])
            .reduce(into: [:]) { $0[$1.name] = $1.value }

        do {
            switch components.path {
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
                return errorBody("unknown endpoint: \(components.path)")
            }
            return audio.statusDictionary()
        } catch {
            return errorBody(String(describing: error))
        }
    }

    private func errorBody(_ message: String) -> [String: Any] {
        var body = audio.statusDictionary()
        body["ok"] = false
        body["error"] = message
        return body
    }
}
