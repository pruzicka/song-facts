# SongFacts

Ikona ♪ v menu baru. Když v Apple Music hraje písnička déle než 10 s, `claude` CLI (Sonnet + web search) o ní dohledá pár odstavců: co to je, kdo za tím stojí, zajímavé souvislosti a doporučení. Text se zobrazí po kliknutí na ikonu.

- Ikona `…` znamená, že se právě hledá (zhruba 20–90 s). Ikona ⚠ znamená chybu (detail je v popoveru).
- Tlačítko **Hledat znovu** obejde cache.
- **Historie** otevře `~/Music/song-facts.md`.
- Okýnko je neaktivující panel: ukáže se samo a nevezme fokus aplikaci, ve které zrovna píšeš. Zavře se kliknutím mimo.
- Nahoře je **obal alba** (z Music, záložně z iTunes Search API).
- **Doporučení jsou klikací:** otevřou album nebo skladbu přímo v Apple Music.
- **⧉ Kopírovat** zkopíruje text do schránky, **⇪ Sdílet** ho pošle přes Zprávy, Mail, AirDrop… i s odkazem na písničku.
- **⌥⌘M** otevře a zavře okýnko odkudkoli.
- **Přednačítání:** když hraje album nebo playlist bez shuffle, dohledá se dopředu i další skladba. Text je pak hotový hned, jak začne hrát.

## Nastavení (⚙︎ v okýnku)
- **Okýnko se otevře samo:** vždy / jen u nových písniček / nikdy (jen po kliknutí)
- **Samo se zavře po:** 15 / 30 / 60 s / nezavírat (dokud je nad okýnkem myš, nezavře se)
- **Začít hledat, když skladba hraje:** 5 / 10 / 30 / 60 s (při přeskakování se nic nespouští)
- **Délka textu:** krátce / normálně / podrobně
- **Model:** Haiku / Sonnet / Opus
- **Jazyk:** čeština / English (přeloží se i celé rozhraní a aktuální text se hned načte znovu)
- **Přednačítat další skladbu** (zap/vyp), **Zkratka ⌥⌘M** (zap/vyp)
- **Smazat cache** (historie zůstane), **Ukončit SongFacts**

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
