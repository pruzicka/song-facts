# SongFacts

A tiny macOS menu bar app that tells you the story behind the song playing in **Apple Music**.

When a track has been playing for a few seconds, SongFacts asks [Claude Code](https://claude.com/claude-code) (with web search) to look it up. It writes a few short paragraphs: what the track is, who's behind it, interesting connections (films, covers, charts, common mix-ups) and what to listen to next. They show up in a small panel under the ♪ icon.

<p align="center">
  <img src="docs/screenshot.png" width="720" alt="SongFacts panel showing background info about a song">
</p>

## Features

- **Follows Apple Music automatically.** It listens for Music's `playerInfo` notifications, so it doesn't poll. Paused tracks, radio and podcasts are ignored.
- **Facts are checked on the web.** Claude runs with `WebSearch`/`WebFetch` and is told to leave out anything it can't verify.
- **Doesn't steal focus.** The panel is a non-activating window, like Spotlight. It can pop up on its own while you keep typing, and it closes when you click anywhere else.
- **Sized to the text.** The panel is as tall as the text. It only scrolls if the text wouldn't fit on screen.
- **Album artwork** comes from Music, with the iTunes Search API as a fallback.
- **Clickable recommendations** open the album or track directly in Apple Music.
- **Copy and Share.** Send the text, with a link to the song, via Messages, Mail, AirDrop and more.
- **Prefetching.** While you play an album or playlist with shuffle off, the next track is researched ahead of time, so its text is ready as soon as it starts.
- **Cache and history.** A song you've played before shows up instantly. Every new song is also added to `~/Music/song-facts.md`.
- **Global shortcut** (default <kbd>⌥⌘M</kbd>, configurable) toggles the panel from anywhere.
- **Czech or English**, covering both the UI and the generated text.

## Settings (⚙︎ in the panel)

| Setting | Options |
|---|---|
| Open panel automatically | always · only for new songs · never (click only) |
| Close automatically after | 15 s · 30 s · 60 s · don't close. It stays open while the mouse is over it. |
| Start searching after the song plays | 5 · 10 · 30 · 60 s. Skipping through tracks costs nothing. |
| Text length | short · normal · detailed |
| Model | Haiku (fastest) · Sonnet (balanced) · Opus (most thorough) |
| Language | Čeština · English |
| Prefetch next song | on / off |
| Shortcut | on / off · **Change shortcut…**: press any combination that includes ⌘, ⌥ or ⌃ |
| Clear cache · Quit | |

Settings are stored in `defaults read com.pruzicka.song-facts`.

## Requirements

- macOS 13 or later, with Apple Music
- Swift toolchain (`swiftc`, from the Xcode Command Line Tools)
- [Claude Code](https://claude.com/claude-code) CLI, logged in, at `~/.local/bin/claude`. Lookups count against your Claude plan.

## Install

```sh
git clone https://github.com/pruzicka/song-facts.git
cd song-facts
./install.sh            # builds ~/Applications/SongFacts.app, adds a login LaunchAgent, starts it
```

On first launch, macOS asks for permission to control **Music**. SongFacts needs it to read the current track, the artwork and the next song in the queue.

```sh
./install.sh uninstall  # stops it and removes the app and LaunchAgent (cache and history are kept)
./build.sh              # just rebuild into ~/Applications/SongFacts.app
```

### Try a lookup without Music

```sh
~/Applications/SongFacts.app/Contents/MacOS/SongFacts --test "Hallelujah|Jeff Buckley|Grace"
```

## How it works

```
Apple Music ──playerInfo──▶ SongFacts ──(after N s)──▶ claude -p … --allowedTools WebSearch,WebFetch
                                │                                │
                                ▼                                ▼
                       ~/Library/Caches/song-facts   ◀── JSON {sections, recommendations}
                                │
                                ▼
                     menu bar panel  +  ~/Music/song-facts.md
```

- Everything lives in one file, `SongFacts.swift` (AppKit, no Xcode project). The prompt is in `buildPrompt`.
- `claude` runs with `--strict-mcp-config`, so it starts quickly without your MCP servers. It uses `--output-format json`.
- Recommendation links and the share URL come from the public iTunes Search API, so no API key is needed.
- The global shortcut uses Carbon `RegisterEventHotKey`, so it needs no Accessibility permission.

## Files

| Path | What |
|---|---|
| `~/Applications/SongFacts.app` | the app |
| `~/Library/LaunchAgents/com.pruzicka.song-facts.plist` | starts it at login |
| `~/Library/Caches/song-facts/` | cached texts, one JSON per song and language |
| `~/Music/song-facts.md` | history of every song looked up |
| `~/Library/Logs/song-facts.log` | log |
