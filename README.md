# MuseScore Audio Sync

Play a backing track **in sync with your MuseScore score** — starting from any measure you click.

> **Requirements: macOS only. MuseScore Studio 4.6 or later.**
> The plugin needs a companion macOS app to play audio (see [How it works](#how-it-works)).
> Windows and Linux are not supported yet.

Select any note in your score, press ▶ in the plugin, and the audio file seeks to the matching
position and starts together with the score. Existing plugins can only start both from the
beginning with a fixed offset — **starting from the middle is what makes this one different**.

![Clicking a note in bar 47 and pressing play: the audio jumps to 1:32 and runs with the score](docs/demo.gif)

**[Download the latest release](https://github.com/hoshi005/musescore-audio-sync/releases/latest)** ·
[Plugin page on musescore.org](https://musescore.org/en/node/394997) ·
[日本語の README はこちら](README.ja.md)

## How it works

MuseScore 4 plugins cannot play audio (QtMultimedia is not bundled), so this project ships two
components: the QML plugin and a small menu bar app that does the playback, talking over HTTP.

```
┌─────────────────────────┐          ┌──────────────────────────┐
│ MuseScore Studio 4      │   HTTP   │ audio-sync-helper        │
│ ┌─────────────────────┐ │ localhost│  (menu bar app)          │
│ │ AudioSync.qml       │─┼─────────▶│  plays via AVFoundation  │
│ │ computes the play   │ │  :9873   │  load/play/pause/seek/   │
│ │ time of selection   │ │          │  volume/rate/status      │
│ └─────────────────────┘ │          └──────────────────────────┘
└─────────────────────────┘
```

- The plugin uses `Cursor.time(includeRepeats)` to compute the play time (ms) of the selected
  position from the score's tempo map
- It seeks the helper to `play time + anchor offset`, then fires the score and the audio together
- **Your audio must have a constant tempo that matches the score** (DAW mockups, click-track
  recordings). Human performances with fluctuating tempo are out of scope for now

## Requirements

- macOS (Apple Silicon / Intel)
- MuseScore Studio 4.6 or later (developed and tested on 4.7.3)

## Setup

Both files are on the [latest release](https://github.com/hoshi005/musescore-audio-sync/releases/latest)
page. **You need both** — the plugin cannot play audio on its own.

1. **Install the helper** — unzip `audio-sync-helper-<version>.zip`, move `audio-sync-helper.app`
   to your Applications folder and launch it. A waveform icon appears in the menu bar.

   The app is signed and notarized by Apple, so it opens normally — no right-click workaround.

2. **Install the plugin** — put `AudioSync.qml` in `~/Documents/MuseScore4/Plugins/`, then launch
   MuseScore and enable **Audio Sync** under [Home] → [Plugins].

3. **Tell the plugin where the helper is** (optional — only for the "launch helper" button)

   Set `helperAppPath` in `~/Documents/MuseScore4/Plugins/audio-sync.ini` to the absolute path
   of `audio-sync-helper.app`.

### Building from source

Only needed if you want to modify the helper.

```bash
cd audio-sync-helper
xcodebuild -project audio-sync-helper.xcodeproj -scheme audio-sync-helper -configuration Debug -derivedDataPath build build
ln -s "$(pwd)/../plugin/AudioSync.qml" ~/Documents/MuseScore4/Plugins/AudioSync.qml
```

## Updating

**Always update the helper and the plugin together, and restart MuseScore.**

MuseScore caches plugin QML, so without a restart the old plugin keeps running. If you update
only the helper and forget to restart, the two versions disagree and the plugin cannot connect
(you will see 🔴 or 🟠).

If it will not connect, click the waveform icon in the menu bar and check the helper. If it says
`Rejected request: …`, the versions are out of sync.

## Usage

1. Start the helper (a waveform icon appears in the menu bar)
2. Open a score in MuseScore and run Audio Sync from the plugins menu
3. Choose the audio file to sync (remembered per score)
4. If the audio has a count-in or leading silence, adjust the **anchor** — where 0 ms of the
   score sits in the audio (±60 s, 10 ms steps)
5. Click any note in the score and press **▶** to play both from there

To verify your setup, export the score itself to MP3 ([File] → [Export]) and use that as the
audio. The tempo matches exactly, so any drift is immediately audible.

## Security

The helper listens on `127.0.0.1:9873` only, so other machines on your network cannot reach it.

On top of that, a request is accepted only if **all** of the following hold — otherwise it gets
`403`. This prevents any web page you happen to have open from driving the helper with
JavaScript (browsers do send requests to loopback addresses).

- `Host` is `127.0.0.1:9873` or `localhost:9873` (blocks DNS rebinding)
- The `X-AudioSync-Client` header is present (browsers cannot set custom headers cross-origin)
- No `Origin` / `Referer` / `Sec-Fetch-*` headers (blocks `<img>` and `<form>` style requests)

No CORS headers are returned either, so a browser cannot read the response.

## Localization

The plugin and the helper are in **English by default**, and switch to Japanese when your
system language is Japanese.

To force a language for the plugin, set `language` in
`~/Documents/MuseScore4/Plugins/audio-sync.ini` to `en` or `ja` and restart MuseScore.

Contributions for other languages are welcome — see `CLAUDE.md` for how the strings are
organised (a single table in `AudioSync.qml`, and a String Catalog for the helper).

## Limitations

- **Always start synced playback from the plugin's ▶ button.** The plugin cannot detect playback
  started with the space bar or MuseScore's own transport
- Audio must have a constant tempo matching the score
- Reopen the plugin after switching to a different score (score-change events are not delivered)

## Repository layout

| Path | Contents |
|------|----------|
| `audio-sync-helper/` | Swift helper app (SwiftUI, menu bar) |
| `plugin/AudioSync.qml` | MuseScore 4 plugin |
| `spike/` | Throwaway code from the feasibility spike (Phase 0) |
| `PLAN.md` | Development plan, HTTP API contract, decision log (Japanese) |
| `docs/RELEASING.md` | Release runbook and pitfalls (Japanese) |
| `docs/demo.gif` | The demo animation used above |
| `CLAUDE.md` | Developer notes and constraints (Japanese) |
| `LICENSE` | GNU General Public License v3.0 |

## License

**GNU General Public License v3.0** (both the plugin and the helper). See [LICENSE](LICENSE).

Copyright (C) 2026 SH Lab (Susumu Hoshikawa)

MuseScore Studio itself is GPL-3.0, and matching it is the least friction for the plugin
ecosystem, so the whole repository uses a single license.
