import Foundation
import Testing

@testable import audio_sync_helper

/// String Catalog の文言が両言語で正しく解決されることを固定する。
///
/// 特にパラメータ付きの文言は、生成シンボルが `defaultValue: "\(arg1)"` という形になるため、
/// **翻訳が引けないと引数だけが出る**（"Listening on 127.0.0.1:9873" ではなく
/// "127.0.0.1:9873" になる）という壊れ方をする。UI を見ないと気付けないので
/// ここで固定しておく。
@MainActor
struct LocalizationTests {

    /// 指定ロケールで解決した文字列を返す。
    private static func resolve(
        _ resource: LocalizedStringResource,
        locale identifier: String
    ) -> String {
        var localized = resource
        localized.locale = Locale(identifier: identifier)
        return String(localized: localized)
    }

    @Test("英語の文言")
    func englishStrings() {
        #expect(Self.resolve(.noAudioLoaded, locale: "en") == "No audio loaded")
        #expect(Self.resolve(.quit, locale: "en") == "Quit")
        #expect(Self.resolve(.serverStartFailed, locale: "en") == "Server failed to start")
        #expect(Self.resolve(.stateStopped, locale: "en") == "Stopped")
        #expect(Self.resolve(.statePlaying, locale: "en") == "Playing")
        #expect(Self.resolve(.statePaused, locale: "en") == "Paused")
    }

    @Test("日本語の文言")
    func japaneseStrings() {
        #expect(Self.resolve(.noAudioLoaded, locale: "ja") == "音源未ロード")
        #expect(Self.resolve(.quit, locale: "ja") == "終了")
        #expect(Self.resolve(.serverStartFailed, locale: "ja") == "サーバ起動失敗")
        #expect(Self.resolve(.stateStopped, locale: "ja") == "停止")
        #expect(Self.resolve(.statePlaying, locale: "ja") == "再生中")
        #expect(Self.resolve(.statePaused, locale: "ja") == "一時停止")
    }

    /// 引数が本文に埋め込まれること（引数だけが出ていないこと）を確かめる。
    @Test("パラメータ付きの文言に引数が埋め込まれる")
    func parameterSubstitution() {
        let address = "127.0.0.1:9873"
        #expect(Self.resolve(.serverListening(address), locale: "en") == "Listening on \(address)")
        #expect(Self.resolve(.serverListening(address), locale: "ja") == "\(address) で待機中")

        let reason = "missing x-audiosync-client header"
        #expect(Self.resolve(.rejectedRequest(reason), locale: "en") == "Rejected request: \(reason)")
        #expect(Self.resolve(.rejectedRequest(reason), locale: "ja") == "拒否したリクエスト: \(reason)")
    }
}
