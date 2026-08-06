import SwiftUI

/// メニューバーから開く状態表示パネル。
struct MenuBarView: View {
    let audio: AudioController
    let server: HelperHTTPServer

    /// 再生位置表示の更新間隔(秒)
    private static let refreshInterval = 0.5

    /// 待機中の表示に出すアドレス(ローカライズ対象ではないので組み立てて渡す)
    private static let listenAddress = "127.0.0.1:\(HelperHTTPServer.port)"

    @State private var stateText = ""
    @State private var positionText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio Sync Helper")
                .font(.headline)

            Label(
                server.isRunning
                    ? String(format: String(localized: "server_listening"), Self.listenAddress)
                    : String(localized: "server_start_failed"),
                systemImage: server.isRunning ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(server.isRunning ? .green : .red)

            if !server.isRunning, let lastError = server.lastError {
                Text(lastError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            // 受け入れ条件で弾いたリクエストの理由。プラグインが古いまま(識別ヘッダ未送信)で
            // 「つながらない」ときの切り分けに使う。
            if let lastRejection = server.lastRejection {
                Text(String(format: String(localized: "rejected_request"), lastRejection))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            Divider()

            if audio.filePath.isEmpty {
                Text("no_audio_loaded")
                    .foregroundStyle(.secondary)
            } else {
                Text(audio.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(stateText)  \(positionText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Divider()

            Button("quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 240)
        .task {
            refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.refreshInterval))
                refresh()
            }
        }
    }

    private func refresh() {
        stateText = switch audio.refreshState() {
        case .stopped: String(localized: "state_stopped")
        case .playing: String(localized: "state_playing")
        case .paused: String(localized: "state_paused")
        }
        positionText = "\(format(ms: audio.positionMs)) / \(format(ms: audio.durationMs))"
    }

    private func format(ms: Int) -> String {
        let totalSeconds = ms / 1000
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}
