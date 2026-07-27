import SwiftUI

/// メニューバーから開く状態表示パネル。
struct MenuBarView: View {
    let audio: AudioController
    let server: HelperHTTPServer

    /// 再生位置表示の更新間隔(秒)
    private static let refreshInterval = 0.5

    @State private var stateText = ""
    @State private var positionText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio Sync Helper")
                .font(.headline)

            Label(
                server.isRunning ? "127.0.0.1:\(String(HelperHTTPServer.port)) で待機中" : "サーバ起動失敗",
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
                Text("拒否したリクエスト: \(lastRejection)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            Divider()

            if audio.filePath.isEmpty {
                Text("音源未ロード")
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

            Button("終了") {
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
        case .stopped: "停止"
        case .playing: "再生中"
        case .paused: "一時停止"
        }
        positionText = "\(format(ms: audio.positionMs)) / \(format(ms: audio.durationMs))"
    }

    private func format(ms: Int) -> String {
        let totalSeconds = ms / 1000
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}
