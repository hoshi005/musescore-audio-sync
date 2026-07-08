import AVFoundation
import Observation

/// 音源ファイルの読み込み・再生・シーク・音量/レート制御を担うコントローラ。
///
/// HTTP サーバから同一(メイン)キュー上で呼ばれる前提のため、排他制御は持たない。
/// 再生終了はデリゲートではなく、状態参照時に `AVAudioPlayer.isPlaying` から導出する。
@Observable
final class AudioController {

    /// 再生状態
    enum State: String {
        case stopped
        case playing
        case paused
    }

    /// 現在の再生状態(参照時に実際のプレイヤー状態と突き合わせて補正する)
    private(set) var state: State = .stopped

    /// ロード中の音源ファイルの絶対パス(未ロード時は空文字)
    private(set) var filePath: String = ""

    /// 音量(0.0〜1.0)。ロード前に設定された値も次のロードに引き継ぐ
    private(set) var volume: Double = 1.0

    /// 再生レート(0.5〜2.0)
    private(set) var rate: Double = 1.0

    private var player: AVAudioPlayer?

    private static let minRate = 0.5
    private static let maxRate = 2.0

    /// 現在の再生位置(ms)
    var positionMs: Int {
        guard let player else { return 0 }
        return Int(player.currentTime * 1000)
    }

    /// 音源の長さ(ms)
    var durationMs: Int {
        guard let player else { return 0 }
        return Int(player.duration * 1000)
    }

    /// ロード済みファイル名(表示用)
    var fileName: String {
        filePath.isEmpty ? "" : (filePath as NSString).lastPathComponent
    }

    /// 音源ファイルを読み込む。既存のプレイヤーは破棄される。
    func load(path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            throw HelperError.fileNotFound(path)
        }
        let newPlayer = try AVAudioPlayer(contentsOf: url)
        newPlayer.enableRate = true
        newPlayer.volume = Float(volume)
        newPlayer.rate = Float(rate)
        newPlayer.prepareToPlay()
        player = newPlayer
        filePath = path
        state = .stopped
    }

    /// 再生を開始する(一時停止中なら再開)。
    func play() throws {
        guard let player else { throw HelperError.notLoaded }
        player.play()
        state = .playing
    }

    /// 一時停止する。
    func pause() throws {
        guard let player else { throw HelperError.notLoaded }
        player.pause()
        state = .paused
    }

    /// 停止して先頭に戻す。
    func stop() throws {
        guard let player else { throw HelperError.notLoaded }
        player.stop()
        player.currentTime = 0
        state = .stopped
    }

    /// 指定位置(ms)へシークする。停止中・一時停止中でも有効。
    /// 負値は 0 にクランプし、音源の長さ以上はエラーを返す
    /// (「play したのに即 stopped」という紛らわしい状態を作らないため)。
    func seek(toMs ms: Int) throws {
        guard let player else { throw HelperError.notLoaded }
        let seconds = Double(ms) / 1000.0
        guard seconds < player.duration else {
            throw HelperError.badRequest("seek position \(ms)ms exceeds duration \(durationMs)ms")
        }
        player.currentTime = max(0.0, seconds)
    }

    /// 音量を設定する(0.0〜1.0 にクランプ)。
    func setVolume(_ value: Double) {
        volume = min(max(0.0, value), 1.0)
        player?.volume = Float(volume)
    }

    /// 再生レートを設定する(0.5〜2.0 にクランプ)。
    func setRate(_ value: Double) {
        rate = min(max(Self.minRate, value), Self.maxRate)
        player?.rate = Float(rate)
    }

    /// 状態を最新化して返す(再生終了の検出を兼ねる)。
    func refreshState() -> State {
        if state == .playing, let player, !player.isPlaying {
            state = .stopped
        }
        return state
    }

    /// `/status` レスポンス用の辞書を生成する。
    /// volume / rate は Double の精度ノイズ(0.29999… 等)を避けるため小数3桁に丸める。
    func statusDictionary() -> [String: Any] {
        [
            "ok": true,
            "state": refreshState().rawValue,
            "positionMs": positionMs,
            "durationMs": durationMs,
            "path": filePath,
            "volume": (volume * 1000).rounded() / 1000,
            "rate": (rate * 1000).rounded() / 1000,
        ]
    }
}

/// ヘルパー内部で発生するエラー。HTTP レスポンスの `error` フィールドに載せる。
enum HelperError: Error, CustomStringConvertible {
    case fileNotFound(String)
    case notLoaded
    case badRequest(String)

    var description: String {
        switch self {
        case .fileNotFound(let path): "file not found: \(path)"
        case .notLoaded: "no audio file loaded"
        case .badRequest(let detail): "bad request: \(detail)"
        }
    }
}
