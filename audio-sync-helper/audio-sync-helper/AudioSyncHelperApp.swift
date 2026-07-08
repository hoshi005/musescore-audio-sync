import SwiftUI

/// MuseScore プラグインから HTTP で操作される音声再生ヘルパー。
/// メニューバー常駐(LSUIElement)で、UI は状態表示と終了のみ。
@main
struct AudioSyncHelperApp: App {
    @State private var audio: AudioController
    @State private var server: HelperHTTPServer

    init() {
        let audio = AudioController()
        let server = HelperHTTPServer(audio: audio)
        server.start()
        _audio = State(initialValue: audio)
        _server = State(initialValue: server)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(audio: audio, server: server)
        } label: {
            Image(systemName: "waveform.badge.magnifyingglass")
        }
        .menuBarExtraStyle(.window)
    }
}
