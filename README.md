# SongFacts

Ikona ♪ v menu baru. Když v Apple Music hraje písnička déle než 10 s, `claude` CLI (Sonnet + web search) o ní dohledá pár odstavců: co to je, kdo za tím stojí, zajímavé souvislosti a doporučení. Text se zobrazí po kliknutí na ikonu.

- Ikona `…` znamená, že se právě hledá (zhruba 20–90 s). Ikona ⚠ znamená chybu (detail je v popoveru).
- Tlačítko **Hledat znovu** obejde cache.
- **Historie** otevře `~/Music/song-facts.md`.

## Nastavení (⚙︎ v okýnku)
- **Okýnko se otevře samo:** vždy / jen u nových písniček / nikdy (jen po kliknutí)
- **Samo se zavře po:** 15 / 30 / 60 s / nezavírat (dokud je nad okýnkem myš, nezavře se)
- **Začít hledat, když skladba hraje:** 5 / 10 / 30 / 60 s (při přeskakování se nic nespouští)
- **Délka textu:** krátce / normálně / podrobně
- **Model:** Haiku / Sonnet / Opus
- **Jazyk:** čeština / English (přeloží se i celé rozhraní a aktuální text se hned načte znovu)

Nastavení se ukládá do `defaults read com.pruzicka.song-facts`.

## Instalace / odinstalace
```sh
./install.sh            # build + LaunchAgent (start po přihlášení) + spuštění
./install.sh uninstall
./build.sh              # jen build do ~/Applications/SongFacts.app
```

## Test bez Music
```sh
~/Applications/SongFacts.app/Contents/MacOS/SongFacts --test "Good Night, Day|Jóhann Jóhannsson|Orphée"
```

## Soubory
- cache: `~/Library/Caches/song-facts/`
- log: `~/Library/Logs/song-facts.log`
- prompt: funkce `buildPrompt` v `SongFacts.swift`
