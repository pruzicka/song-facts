# SongFacts

A tiny macOS menu bar app that tells you the story behind the song playing in **Apple Music**.

When a track has been playing for a few seconds, SongFacts asks an AI with web search (by default [Claude Code](https://claude.com/claude-code); Codex, opencode or any OpenAI-compatible API also work) to look it up. It writes a few short paragraphs: what the track is, who's behind it, interesting connections (films, covers, charts, common mix-ups) and what to listen to next. They show up in a small panel under the ♪ icon.

<p align="center">
  <img src="docs/screenshot.png" width="720" alt="SongFacts panel showing background info about a song">
</p>

## Features

- **Follows Apple Music automatically.** It listens for Music's `playerInfo` notifications, so it doesn't poll. Paused tracks, radio and podcasts are ignored.
- **Facts are checked on the web.** The AI searches the web and is told to leave out anything it can't verify.
- **Pick your AI:** Claude Code, Codex, opencode, or any OpenAI-compatible API (OpenAI, OpenRouter, Perplexity, Groq, Ollama, LM Studio). See [AI providers](#ai-providers).
- **Doesn't steal focus.** The panel is a non-activating window, like Spotlight. It can pop up on its own while you keep typing, and it closes when you click anywhere else.
- **Sized to the text.** The panel is as tall as the text. It only scrolls if the text wouldn't fit on screen.
- **Album artwork** comes from Music, with the iTunes Search API as a fallback.
- **Clickable recommendations** open the album or track directly in Apple Music. The first link always goes to the artist's page.
- **Copy and Share.** Send the text, with a link to the song, via Messages, Mail, AirDrop and more.
- **Prefetching.** While you play an album or playlist with shuffle off, the next track is researched ahead of time, so its text is ready as soon as it starts.
- **Cache and history.** A song you've played before shows up instantly. Every new song is also added to `~/Music/song-facts.md`.
- **Global shortcut** (default <kbd>⌥⌘M</kbd>, configurable) toggles the panel from anywhere.
- **Czech or English**, covering both the UI and the generated text.

## Settings

**⚙︎ → Settings…** (<kbd>⌘,</kbd>) opens a window with two tabs:

| General | |
|---|---|
| Open panel automatically | always · only for new songs · never (click only) |
| Close automatically after | 15 s · 30 s · 60 s · don't close. It stays open while the mouse is over it. |
| Start searching after the song plays | 5 · 10 · 30 · 60 s. Skipping through tracks costs nothing. |
| Text length | short · normal · detailed |
| Language | Čeština · English |
| Prefetch next song | on / off |
| Keyboard shortcut | on / off · **Change…**: press any combination that includes ⌘, ⌥ or ⌃ |

The **AI** tab picks the provider and model, holds the API settings, and has a **Test** button that looks up a sample song.

The ⚙︎ menu keeps the quick options: auto-open, language, clear cache and quit. Settings are stored in `defaults read com.pruzicka.song-facts`.

## AI providers

| Provider | Needs | Web search | Model field |
|---|---|---|---|
| **Claude Code** (default) | `claude` CLI, logged in | yes | `haiku` · `sonnet` · `opus` |
| **Codex** | `codex` CLI, logged in (`codex login`) | yes (`--search`) | empty = Codex default, or a model name |
| **opencode** | `opencode` CLI with a configured provider | depends on the model and setup | `provider/model` (see `opencode models`) |
| **OpenAI-compatible API** | base URL + API key + model | Perplexity: yes · OpenRouter: models ending in `:online` · others: no | any model the endpoint serves |

API presets cover OpenAI, OpenRouter, Perplexity, Groq, Ollama (`http://localhost:11434/v1`) and LM Studio (`http://localhost:1234/v1`). Local servers need no key. **API keys are stored in the macOS Keychain**, never in preferences.

> Without web search, the model writes from memory. SongFacts then tells it to stick to what it's sure about, but mistakes are more likely. The settings window warns about this.

CLIs run isolated from your own setup: Claude with `--setting-sources local --strict-mcp-config`, Codex with `--ignore-user-config -s read-only`, opencode with `--pure`. Your plugins, hooks and MCP servers don't load, and the lookup can't change files.

## Requirements

- macOS 13 or later, with Apple Music
- Swift toolchain (`swiftc`, from the Xcode Command Line Tools)
- One AI provider (see above). The default is the [Claude Code](https://claude.com/claude-code) CLI, logged in. Lookups count against your plan or API usage.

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
# optional, not saved: --provider claude|codex|opencode|openai  --model NAME  --base-url URL
```

## How it works

```
Apple Music ──playerInfo──▶ SongFacts ──(after N s)──▶ claude / codex / opencode / HTTP API
                                │                                │
                                ▼                                ▼
                       ~/Library/Caches/song-facts   ◀── JSON {sections, recommendations}
                                │
                                ▼
                     menu bar panel  +  ~/Music/song-facts.md
```

- Everything lives in one file, `SongFacts.swift` (AppKit, no Xcode project). The prompt is in `buildPrompt`.
- Replies are JSON (`sections`, `recommendations`). Codex enforces it with `--output-schema`, and the other providers' replies are parsed leniently.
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
