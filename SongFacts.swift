// SongFacts — menu bar app showing background info about the song playing in Apple Music.
// Build: ./build.sh

import AppKit
import Carbon
import CryptoKit

// MARK: - Model

struct Track: Equatable {
    let name: String
    let artist: String
    let album: String

    var key: String {
        let raw = "\(artist.lowercased())|\(name.lowercased())"
        return Insecure.SHA1.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct Recommendation: Codable {
    let title: String   // "Artist – Album/Track", used as Apple Music search term
    let why: String?

    init(title: String, why: String?) { self.title = title; self.why = why }

    /// Accepts the new object form and the old plain-string form ("Title – why").
    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            let parts = s.components(separatedBy: " – ")
            switch parts.count {
            case 1: title = s; why = nil
            case 2: title = parts[0]; why = parts[1]                       // "Album – why"
            default: title = parts[0...1].joined(separator: " – ")          // "Artist – Album – why"
                     why = parts[2...].joined(separator: " – ")
            }
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        why = try c.decodeIfPresent(String.self, forKey: .why)
    }

    var line: String { why.map { "\(title) – \($0)" } ?? title }
}

struct Facts: Codable {
    struct Section: Codable {
        let heading: String?
        let text: String
    }
    let sections: [Section]
    let recommendations: [Recommendation]?
}

enum State {
    case idle                    // nothing playing
    case waiting(Track)          // debounce before searching
    case loading(Track)
    case loaded(Track, Facts)
    case failed(Track, String)

    var track: Track? {
        switch self {
        case .idle: return nil
        case .waiting(let t), .loading(let t), .loaded(let t, _), .failed(let t, _): return t
        }
    }
}

// MARK: - Paths & config

let home = FileManager.default.homeDirectoryForCurrentUser
let cacheDir = home.appendingPathComponent("Library/Caches/song-facts", isDirectory: true)
let historyFile = home.appendingPathComponent("Music/song-facts.md")
let claudePath = home.appendingPathComponent(".local/bin/claude").path
let claudeTimeout: TimeInterval = 150

// MARK: - Settings (UserDefaults)

enum AutoOpen: String, CaseIterable { case always, newOnly, never }
enum Length: String, CaseIterable { case short, normal, long }

enum Settings {
    static let d = UserDefaults.standard
    static var autoOpen: AutoOpen {
        get { AutoOpen(rawValue: d.string(forKey: "autoOpen") ?? "") ?? .always }
        set { d.set(newValue.rawValue, forKey: "autoOpen") }
    }
    static var autoCloseSeconds: Int {   // 0 = never auto-close
        get { d.object(forKey: "autoClose") as? Int ?? 30 }
        set { d.set(newValue, forKey: "autoClose") }
    }
    static var debounceSeconds: Int {
        get { d.object(forKey: "debounce") as? Int ?? 10 }
        set { d.set(newValue, forKey: "debounce") }
    }
    static var length: Length {
        get { Length(rawValue: d.string(forKey: "length") ?? "") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "length") }
    }
    static var model: String {
        get { d.string(forKey: "model") ?? "sonnet" }
        set { d.set(newValue, forKey: "model") }
    }
    static var language: String {   // "cs" | "en"
        get { d.string(forKey: "language") ?? "cs" }
        set { d.set(newValue, forKey: "language") }
    }
    static var prefetch: Bool {
        get { d.object(forKey: "prefetch") as? Bool ?? true }
        set { d.set(newValue, forKey: "prefetch") }
    }
    static var hotkey: Bool {
        get { d.object(forKey: "hotkey") as? Bool ?? true }
        set { d.set(newValue, forKey: "hotkey") }
    }
    /// Carbon key code + Carbon modifier mask + display label of the global shortcut.
    static var hotkeyCode: Int {
        get { d.object(forKey: "hotkeyCode") as? Int ?? kVK_ANSI_M }
        set { d.set(newValue, forKey: "hotkeyCode") }
    }
    static var hotkeyMods: Int {
        get { d.object(forKey: "hotkeyMods") as? Int ?? (cmdKey | optionKey) }
        set { d.set(newValue, forKey: "hotkeyMods") }
    }
    static var hotkeyLabel: String {
        get { d.string(forKey: "hotkeyLabel") ?? "⌥⌘M" }
        set { d.set(newValue, forKey: "hotkeyLabel") }
    }
}

func log(_ s: String) {
    FileHandle.standardError.write("[\(Date())] \(s)\n".data(using: .utf8)!)
}

/// UI string in the selected language.
func L(_ cs: String, _ en: String) -> String { Settings.language == "en" ? en : cs }

// MARK: - Prompt

func buildPrompt(_ t: Track) -> String {
    let lengthHint: String
    switch Settings.length {
    case .short: lengthHint = "60–90 slov, jen to nejzajímavější"
    case .normal: lengthHint = "120–200 slov"
    case .long: lengthHint = "250–350 slov, klidně víc detailů a souvislostí"
    }
    return """
    Právě poslouchám v Apple Music skladbu:
    Název: \(t.name)
    Interpret: \(t.artist)
    Album: \(t.album)

    Najdi na webu (použij WebSearch, případně WebFetch) zajímavosti o této skladbě a napiš mi je česky, \
    konverzačně, jako kamarád, který se v hudbě vyzná. Celkem zhruba \(lengthHint).
    \(Settings.language == "en" ? "DŮLEŽITÉ: Celou odpověď (všechny texty v JSON) napiš ANGLICKY." : "")

    Obsah, v tomto pořadí (sekci vynech, pokud k ní nemáš ověřená fakta):
    1. Co to je – z jakého alba, rok, vydavatelství, kontext vzniku (inspirace, koncept). \
    Je to filmová hudba, nebo ne? Původní verze, nebo cover?
    2. Kdo za tím je – autor/interpret a zajímaví spolupracovníci a čím se proslavili.
    3. Souvislosti – filmy, seriály, reklamy, coververze, žebříčky, ocenění; s čím si to lidé často pletou a proč.
    4. Doporučení – 2–4 další díla od autora nebo podobná hudba („Jestli se ti líbí…“).

    Pravidla:
    - I u doporučení ověř, z jakého alba/roku dílo je – nepřiřazuj skladby ke špatným albům.
    - Uváděj jen fakta, která jsi ověřil na webu. Nic si nevymýšlej. Když si nejsi jistý, radši to vynech.
    - Pokud skladbu nenajdeš, napiš to krátce a řekni aspoň něco ověřeného o interpretovi.
    - Krátké odstavce, žádné markdown formátování (žádné **, #, odrážky).

    Ukázka tónu a stylu (jiná skladba):
    \"\"\"
    Good Night, Day je skladba z alba Orphée od Jóhanna Jóhannssona (Deutsche Grammophon, 2016) – \
    jeho autorské album, ne soundtrack. Inspirací byl mýtus o Orfeově cestě do podsvětí a Ovidiovy Proměny. \
    Na violoncello na něm hraje Hildur Guðnadóttir – ta později složila hudbu k Černobylu a získala Oscara za Jokera.

    Proč si to spojuješ s Arrivalem: Jóhannsson složil hudbu k Arrival (2016) – stejný rok jako Orphée, \
    velmi podobný zvuk, smyčce, melancholie. Ale nejslavnější skladba z Arrivalu (ta na začátku a konci filmu) \
    není od něj – je to On the Nature of Daylight od Maxe Richtera. Má velmi podobnou atmosféru, takže se to snadno splete.
    \"\"\"

    Odpověz POUZE validním JSON objektem, bez dalšího textu a bez ``` bloků, v tomto tvaru:
    {"sections": [{"heading": null nebo krátký nadpis končící dvojtečkou, "text": "odstavec"}], \
    "recommendations": [{"title": "Interpret – Název alba nebo skladby", "why": "krátce proč (rok, nálada…)"}]}
    První sekce má heading null. Doporučení dej jen do pole recommendations, ne do sekcí.
    "title" doporučení musí obsahovat jen interpreta a přesný název díla (podle něj se hledá v Apple Music).
    """
}

// MARK: - Claude runner

final class ClaudeRunner {
    private var process: Process?
    private(set) var track: Track?

    var isBusy: Bool { process?.isRunning ?? false }

    func cancel() {
        if let p = process, p.isRunning {
            log("cancelling running claude")
            p.terminate()
        }
        process = nil
        track = nil
    }

    func run(_ track: Track, completion: @escaping (Result<Facts, Error>) -> Void) {
        cancel()
        self.track = track
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = [
            "-p", buildPrompt(track),
            "--model", Settings.model,
            "--allowedTools", "WebSearch,WebFetch",
            "--strict-mcp-config",
            // Don't load the user's settings, plugins, hooks or skills: they can touch ~/Documents
            // etc., which macOS attributes to SongFacts (repeated "access Documents" prompts).
            "--setting-sources", "local",
            "--disable-slash-commands",
            "--output-format", "json",
        ]
        p.currentDirectoryURL = cacheDir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        process = p

        let timeout = DispatchWorkItem { [weak p] in
            if let p = p, p.isRunning { log("claude timeout"); p.terminate() }
        }

        DispatchQueue.global().async {
            do { try p.run() } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + claudeTimeout, execute: timeout)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            timeout.cancel()
            let result: Result<Facts, Error>
            if p.terminationReason == .uncaughtSignal || (p.terminationStatus != 0 && data.isEmpty) {
                result = .failure(NSError(domain: "SongFacts", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: L("claude skončil (status \(p.terminationStatus))", "claude exited (status \(p.terminationStatus))")]))
            } else {
                result = Result { try Self.parse(data) }
            }
            DispatchQueue.main.async {
                // Ignore results from a process that was cancelled/replaced.
                guard self.process === p else { return }
                self.process = nil
                self.track = nil
                completion(result)
            }
        }
    }

    static func parse(_ data: Data) throws -> Facts {
        guard let outer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = outer["result"] as? String else {
            throw NSError(domain: "SongFacts", code: 2,
                userInfo: [NSLocalizedDescriptionKey: L("Neočekávaný výstup z claude", "Unexpected output from claude")])
        }
        if (outer["is_error"] as? Bool) == true {
            throw NSError(domain: "SongFacts", code: 3, userInfo: [NSLocalizedDescriptionKey: text])
        }
        // Extract the JSON object even if the model wrapped it in prose or code fences.
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
           let facts = try? JSONDecoder().decode(Facts.self, from: Data(text[start...end].utf8)) {
            return facts
        }
        // Fallback: show the raw text as a single section.
        return Facts(sections: [.init(heading: nil, text: text.trimmingCharacters(in: .whitespacesAndNewlines))],
                     recommendations: nil)
    }
}

// MARK: - Apple Music catalog (iTunes Search API, no key needed)

enum AppleCatalog {
    struct SongInfo { let url: URL?; let artworkURL: URL? }
    static var songCache: [String: SongInfo] = [:]
    static let country = (Locale.current.region?.identifier ?? "US").lowercased()

    private static func searchAll(_ term: String, entity: String, limit: Int,
                                  _ done: @escaping ([[String: Any]]) -> Void) {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: term), .init(name: "entity", value: entity),
                        .init(name: "limit", value: String(limit)), .init(name: "country", value: country)]
        URLSession.shared.dataTask(with: c.url!) { data, _, _ in
            let all = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["results"] as? [[String: Any]] } ?? []
            DispatchQueue.main.async { done(all) }
        }.resume()
    }

    private static func search(_ term: String, entity: String, _ done: @escaping ([String: Any]?) -> Void) {
        searchAll(term, entity: entity, limit: 1) { done($0.first) }
    }

    /// "Odi et Amo (Remastered)" / "Song - 2011 Remaster" → "odi et amo" / "song"
    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .components(separatedBy: " - ")[0]
            .trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Open music.apple.com links in the Music app instead of the browser.
    static func musicApp(_ url: URL) -> URL {
        URL(string: url.absoluteString.replacingOccurrences(of: "https://", with: "music://")) ?? url
    }

    static func searchURL(_ term: String) -> URL {
        var c = URLComponents(string: "music://music.apple.com/search")!
        c.queryItems = [.init(name: "term", value: term)]
        return c.url!
    }

    static func lookupSong(_ t: Track, _ done: @escaping (SongInfo) -> Void) {
        if let hit = songCache[t.key] { done(hit); return }
        search("\(t.artist) \(t.name)", entity: "song") { r in
            let url = (r?["trackViewUrl"] as? String).flatMap(URL.init(string:))
            let art = (r?["artworkUrl100"] as? String)
                .map { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }
                .flatMap(URL.init(string:))
            let info = SongInfo(url: url, artworkURL: art)
            songCache[t.key] = info
            done(info)
        }
    }

    /// Next song on the current track's album (catalog playback has no scriptable playlist).
    static func nextOnAlbum(_ t: Track, _ done: @escaping (Track?) -> Void) {
        searchAll("\(t.artist) \(t.album)", entity: "album", limit: 10) { albums in
            // Prefer the exact edition that is playing.
            let album = albums.first { normalize($0["collectionName"] as? String ?? "") == normalize(t.album) } ?? albums.first
            guard let id = album?["collectionId"] as? Int else { done(nil); return }
            var c = URLComponents(string: "https://itunes.apple.com/lookup")!
            c.queryItems = [.init(name: "id", value: String(id)), .init(name: "entity", value: "song"),
                            .init(name: "country", value: country)]
            URLSession.shared.dataTask(with: c.url!) { data, _, _ in
                let songs = (data
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["results"] as? [[String: Any]] ?? [])
                    .filter { ($0["wrapperType"] as? String) == "track" }
                    .sorted { (($0["discNumber"] as? Int ?? 0), ($0["trackNumber"] as? Int ?? 0))
                            < (($1["discNumber"] as? Int ?? 0), ($1["trackNumber"] as? Int ?? 0)) }
                let names = songs.map { normalize($0["trackName"] as? String ?? "") }
                var next: Track?
                if let i = names.firstIndex(of: normalize(t.name)), i + 1 < songs.count {
                    let s = songs[i + 1]
                    next = Track(name: s["trackName"] as? String ?? "",
                                 artist: s["artistName"] as? String ?? t.artist,
                                 album: s["collectionName"] as? String ?? t.album)
                }
                DispatchQueue.main.async { done(next?.name.isEmpty == false ? next : nil) }
            }.resume()
        }
    }

    /// Album first, then song; falls back to a Music search page.
    /// Opens a recommendation ("Artist – Album or Track") in Music. A result is only accepted
    /// when its artist matches — "Eminem – Houdini" must not open Dua Lipa's "Houdini".
    static func open(_ title: String) {
        let clean = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        let parts = clean.components(separatedBy: " – ")
        let artist = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : ""
        let work = parts.count >= 2 ? parts[1...].joined(separator: " – ").trimmingCharacters(in: .whitespaces) : clean
        let term = artist.isEmpty ? work : "\(artist) \(work)"

        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        func artistOK(_ r: [String: Any]) -> Bool {
            guard !artist.isEmpty else { return true }
            let a = fold(r["artistName"] as? String ?? ""), want = fold(artist)
            return a.contains(want) || want.contains(a)
        }
        func nameOK(_ r: [String: Any], _ key: String) -> Bool {
            let n = fold(normalize(r[key] as? String ?? "")), w = fold(normalize(work))
            return n == w || n.hasPrefix(w) || w.hasPrefix(n)
        }
        func pick(_ rs: [[String: Any]], _ nameKey: String, _ urlKey: String) -> URL? {
            let ok = rs.filter(artistOK)
            let best = ok.first { nameOK($0, nameKey) }
            return (best?[urlKey] as? String).flatMap(URL.init(string:))
        }

        searchAll(term, entity: "album", limit: 15) { albums in
            if let u = pick(albums, "collectionName", "collectionViewUrl") { NSWorkspace.shared.open(musicApp(u)); return }
            searchAll(term, entity: "song", limit: 15) { songs in
                if let u = pick(songs, "trackName", "trackViewUrl") { NSWorkspace.shared.open(musicApp(u)); return }
                NSWorkspace.shared.open(searchURL(term))   // let Music's own search decide
            }
        }
    }
}

// MARK: - Apple Music scripting

enum MusicScript {
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    static func run(_ src: String) -> NSAppleEventDescriptor? {
        guard isRunning else { return nil }
        var err: NSDictionary?
        return NSAppleScript(source: src)?.executeAndReturnError(&err)
    }

    static func parseTrack(_ s: String?) -> Track? {
        let p = (s ?? "").components(separatedBy: "\n")
        guard p.count == 3, !p[0].isEmpty, !p[1].isEmpty else { return nil }
        return Track(name: p[0], artist: p[1], album: p[2])
    }

    static func currentTrack() -> Track? {
        parseTrack(run("""
        tell application "Music"
            if player state is playing then
                return (name of current track) & "\\n" & (artist of current track) & "\\n" & (album of current track)
            end if
        end tell
        return ""
        """)?.stringValue)
    }

    /// Next track in the current playlist/album; nil when shuffling or at the end.
    static func nextTrack() -> Track? {
        parseTrack(run("""
        tell application "Music"
            try
                if shuffle enabled then return ""
                set pl to current playlist
                set i to index of current track
                if i < (count of tracks of pl) then
                    set t to track (i + 1) of pl
                    return (name of t) & "\\n" & (artist of t) & "\\n" & (album of t)
                end if
            end try
        end tell
        return ""
        """)?.stringValue)
    }

    static func shuffleEnabled() -> Bool {
        run("""
        tell application "Music"
            try
                return shuffle enabled
            end try
        end tell
        return false
        """)?.booleanValue ?? false
    }

    static func currentArtwork() -> NSImage? {
        guard let d = run("""
        tell application "Music"
            try
                return raw data of artwork 1 of current track
            end try
        end tell
        return ""
        """)?.data, d.count > 100 else { return nil }
        return NSImage(data: d)
    }
}

// MARK: - Cache & history

enum Store {
    /// Language is part of the cache key (Czech keeps the plain key for backward compatibility).
    static func file(_ t: Track) -> URL {
        let suffix = Settings.language == "cs" ? "" : "-\(Settings.language)"
        return cacheDir.appendingPathComponent("\(t.key)\(suffix).json")
    }

    static func load(_ t: Track) -> Facts? {
        guard let data = try? Data(contentsOf: file(t)) else { return nil }
        return try? JSONDecoder().decode(Facts.self, from: data)
    }

    static func save(_ t: Track, _ f: Facts) {
        if let data = try? JSONEncoder().encode(f) { try? data.write(to: file(t)) }
    }

    static func clear() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "json" {
            try? fm.removeItem(at: f)
        }
    }

    static func plainText(_ t: Track, _ f: Facts, url: URL?) -> String {
        var s = "\(t.name) — \(t.artist)\(t.album.isEmpty ? "" : " (\(t.album))")\n\n"
        for sec in f.sections {
            if let h = sec.heading, !h.isEmpty { s += h + " " }
            s += sec.text + "\n\n"
        }
        if let r = f.recommendations, !r.isEmpty {
            s += L("Jestli se ti líbí:", "If you like it:") + "\n" + r.map { "• \($0.line)" }.joined(separator: "\n") + "\n"
        }
        if let url = url { s += "\n\(url.absoluteString)\n" }
        return s
    }

    static func appendHistory(_ t: Track, _ f: Facts) {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        var md = "\n## \(t.name) — \(t.artist)\n*\(t.album) · \(df.string(from: Date()))*\n\n"
        for s in f.sections {
            if let h = s.heading, !h.isEmpty { md += "**\(h)** " }
            md += s.text + "\n\n"
        }
        if let r = f.recommendations, !r.isEmpty {
            md += "**\(L("Jestli se ti líbí:", "If you like it:"))**\n" + r.map { "- \($0.line)" }.joined(separator: "\n") + "\n"
        }
        if !FileManager.default.fileExists(atPath: historyFile.path) {
            try? "# Song Facts\n".write(to: historyFile, atomically: true, encoding: .utf8)
        }
        if let h = try? FileHandle(forWritingTo: historyFile) {
            h.seekToEndOfFile()
            h.write(md.data(using: .utf8)!)
            try? h.close()
        }
    }
}

// MARK: - Global hotkey (configurable, default ⌥⌘M; Carbon — no Accessibility permission needed)

var hotKeyAction: (() -> Void)?
private var hotKeyRef: EventHotKeyRef?
private var hotKeyHandlerInstalled = false

/// Registers the shortcut from Settings. Returns false if macOS refused it (e.g. taken by another app).
@discardableResult
func setHotKey(enabled: Bool) -> Bool {
    if !hotKeyHandlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { hotKeyAction?() }
            return noErr
        }, 1, &spec, nil, nil)
        hotKeyHandlerInstalled = true
    }
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    guard enabled else { return true }
    let id = EventHotKeyID(signature: OSType(0x53464B59), id: 1)   // 'SFKY'
    let status = RegisterEventHotKey(UInt32(Settings.hotkeyCode), UInt32(Settings.hotkeyMods), id,
                                     GetApplicationEventTarget(), 0, &hotKeyRef)
    return status == noErr
}

enum ShortcutRecorder {
    static func carbonMods(_ f: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        if f.contains(.shift) { m |= shiftKey }
        return m
    }

    static func label(_ e: NSEvent) -> String {
        let f = e.modifierFlags
        var s = ""
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        let named: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        let key = named[Int(e.keyCode)] ?? (e.charactersIgnoringModifiers ?? "?").uppercased()
        return s + key
    }

    /// Modal dialog: press a new shortcut (needs ⌘, ⌥ or ⌃), Esc cancels. Returns true when changed.
    static func run() -> Bool {
        NSApp.activate(ignoringOtherApps: true)   // the user asked for it — focus is fine here
        let alert = NSAlert()
        alert.messageText = L("Stiskni novou zkratku", "Press the new shortcut")
        alert.informativeText = L("Musí obsahovat ⌘, ⌥ nebo ⌃. Aktuální: ", "It must include ⌘, ⌥ or ⌃. Current: ")
            + Settings.hotkeyLabel
        alert.addButton(withTitle: L("Zrušit", "Cancel"))
        alert.addButton(withTitle: L("Výchozí (⌥⌘M)", "Default (⌥⌘M)"))

        let old = (Settings.hotkeyCode, Settings.hotkeyMods, Settings.hotkeyLabel)
        setHotKey(enabled: false)   // don't trigger the old one while recording
        var recorded = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == UInt16(kVK_Escape) { NSApp.stopModal(withCode: .alertFirstButtonReturn); return nil }
            let mods = carbonMods(e.modifierFlags)
            guard mods & (cmdKey | optionKey | controlKey) != 0 else { NSSound.beep(); return nil }
            Settings.hotkeyCode = Int(e.keyCode)
            Settings.hotkeyMods = mods
            Settings.hotkeyLabel = label(e)
            recorded = true
            NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: 1000))
            return nil
        }
        let response = alert.runModal()
        if let m = monitor { NSEvent.removeMonitor(m) }

        if response == .alertSecondButtonReturn {
            Settings.hotkeyCode = kVK_ANSI_M; Settings.hotkeyMods = cmdKey | optionKey; Settings.hotkeyLabel = "⌥⌘M"
            recorded = true
        }
        if recorded {
            Settings.hotkey = true
            if !setHotKey(enabled: true) {
                (Settings.hotkeyCode, Settings.hotkeyMods, Settings.hotkeyLabel) = old
                setHotKey(enabled: true)
                let fail = NSAlert()
                fail.messageText = L("Tuhle zkratku nejde použít", "That shortcut can't be used")
                fail.informativeText = L("Nejspíš ji už používá jiná aplikace. Zůstává ", "Another app probably uses it. Keeping ")
                    + old.2
                fail.runModal()
                return false
            }
            return true
        }
        setHotKey(enabled: Settings.hotkey)   // cancelled: restore
        return false
    }
}

// MARK: - Popover content

final class ClosureMenuItem: NSMenuItem {
    let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func fire() { handler() }
}

final class FactsViewController: NSViewController, NSTextViewDelegate {
    let textView = NSTextView()
    let scroll = NSScrollView()
    let artworkView = NSImageView()
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let refreshButton = NSButton(title: "", target: nil, action: nil)
    let historyButton = NSButton(title: "", target: nil, action: nil)
    let copyButton = NSButton()
    let shareButton = NSButton()
    let gearButton = NSButton()

    var onRefresh: (() -> Void)?
    var onLanguageChanged: (() -> Void)?
    var onHotkeyChanged: (() -> Void)?
    var onCacheCleared: (() -> Void)?
    var songURL: (() -> URL?)?

    private var state: State = .idle

    static let width: CGFloat = 400
    static let artSize: CGFloat = 56
    static let textInsetX: CGFloat = 16

    private func iconButton(_ b: NSButton, _ symbol: String, _ tip: String, _ action: Selector) {
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        b.imagePosition = .imageOnly
        b.toolTip = tip
        b.target = self
        b.action = action
    }

    let bar = NSStackView()
    let sep = NSBox()

    override func loadView() {
        // Manual frame layout (top-down) — every height is computed, nothing is guessed.
        artworkView.wantsLayer = true
        artworkView.layer?.cornerRadius = 6
        artworkView.layer?.masksToBounds = true
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = .boldSystemFont(ofSize: 14)
        titleLabel.maximumNumberOfLines = 2
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.maximumNumberOfLines = 2

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.delegate = self
        textView.textContainerInset = NSSize(width: Self.textInsetX, height: 0)
        textView.isVerticallyResizable = false
        textView.textContainer?.widthTracksTextView = false
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay   // scroller never steals text width
        scroll.drawsBackground = false

        refreshButton.target = self; refreshButton.action = #selector(refreshTapped)
        historyButton.target = self; historyButton.action = #selector(historyTapped)
        iconButton(copyButton, "doc.on.doc", "Copy", #selector(copyTapped))
        iconButton(shareButton, "square.and.arrow.up", "Share", #selector(shareTapped(_:)))
        iconButton(gearButton, "gearshape", "Settings", #selector(settingsTapped(_:)))
        for b in [refreshButton, historyButton, copyButton, shareButton, gearButton] {
            b.bezelStyle = .rounded; b.controlSize = .small
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.setViews([refreshButton, historyButton, spacer, copyButton, shareButton, gearButton], in: .leading)
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        sep.boxType = .separator

        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        for v in [artworkView, titleLabel, subtitleLabel, scroll, sep, bar] as [NSView] { root.addSubview(v) }
        view = root
    }

    /// Lay everything out for the current content; returns the total height.
    private func layout() -> CGFloat {
        let W = Self.width, pad: CGFloat = 16
        var y: CGFloat = 18   // top padding

        // Header
        let hasHeader = !artworkView.isHidden
        if hasHeader {
            let art = Self.artSize
            artworkView.frame = NSRect(x: pad, y: y, width: art, height: art)
            let lx = pad + art + 12, lw = W - lx - pad
            let th = ceil(titleLabel.sizeThatFits(NSSize(width: lw, height: .greatestFiniteMagnitude)).height)
            let sh = ceil(subtitleLabel.sizeThatFits(NSSize(width: lw, height: .greatestFiniteMagnitude)).height)
            let block = th + 2 + sh
            let ly = y + max(0, (art - block) / 2)
            titleLabel.frame = NSRect(x: lx, y: ly, width: lw, height: th)
            subtitleLabel.frame = NSRect(x: lx, y: ly + th + 2, width: lw, height: sh)
            y += max(art, block) + 14
        }

        // Body text: exact height of the laid-out text
        var textH: CGFloat = 20
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            tc.containerSize = NSSize(width: W - 2 * Self.textInsetX, height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            textH = ceil(lm.usedRect(for: tc).height)
        }
        let screenH = (view.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let maxH = max(200, screenH - 200)   // scroll only if it can't fit on screen
        let scrollH = min(textH, maxH)
        textView.frame = NSRect(x: 0, y: 0, width: W, height: textH)
        scroll.frame = NSRect(x: 0, y: y, width: W, height: scrollH)
        y += scrollH + 14

        // Separator + bottom bar
        sep.frame = NSRect(x: 12, y: y, width: W - 24, height: 1)
        y += 1 + 8
        bar.frame = NSRect(x: 0, y: y, width: W, height: 24)
        y += 24 + 10   // bottom padding
        return y
    }

    // MARK: Actions

    @objc func refreshTapped() { onRefresh?() }
    @objc func historyTapped() { NSWorkspace.shared.open(historyFile) }

    private var plainText: String? {
        guard case .loaded(let t, let f) = state else { return nil }
        return Store.plainText(t, f, url: songURL?())
    }

    @objc func copyTapped() {
        guard let text = plainText else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
        }
    }

    @objc func shareTapped(_ sender: NSButton) {
        var items: [Any] = []
        if let text = plainText { items.append(text) }
        else if let t = state.track { items.append("\(t.name) — \(t.artist)") }
        if let url = songURL?() { items.append(url) }
        guard !items.isEmpty else { NSSound.beep(); return }
        NSSharingServicePicker(items: items).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.scheme == "songfacts",
              case .loaded(_, let f) = state, let recs = f.recommendations,
              let i = Int(url.lastPathComponent), recs.indices.contains(i) else { return false }
        AppleCatalog.open(recs[i].title)
        return true
    }

    @objc func settingsTapped(_ sender: NSButton) {
        let m = NSMenu()
        func header(_ t: String) { m.addItem(NSMenuItem.sectionHeader(title: t)) }
        func item(_ title: String, _ on: Bool, _ action: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, action: action)
            i.state = on ? .on : .off
            m.addItem(i)
        }
        header(L("Okýnko se otevře samo", "Open popup automatically"))
        item(L("Vždy", "Always"), Settings.autoOpen == .always) { Settings.autoOpen = .always }
        item(L("Jen u nových písniček", "Only for new songs"), Settings.autoOpen == .newOnly) { Settings.autoOpen = .newOnly }
        item(L("Nikdy – jen po kliknutí", "Never – only on click"), Settings.autoOpen == .never) { Settings.autoOpen = .never }
        m.addItem(.separator())
        header(L("Samo se zavře po", "Close automatically after"))
        for (t, v) in [("15 s", 15), ("30 s", 30), ("60 s", 60), (L("Nezavírat", "Don't close"), 0)] {
            item(t, Settings.autoCloseSeconds == v) { Settings.autoCloseSeconds = v }
        }
        m.addItem(.separator())
        header(L("Začít hledat, když skladba hraje", "Start searching after the song plays"))
        for (t, v) in [("5 s", 5), ("10 s", 10), ("30 s", 30), ("60 s", 60)] {
            item(t, Settings.debounceSeconds == v) { Settings.debounceSeconds = v }
        }
        m.addItem(.separator())
        header(L("Délka textu", "Text length"))
        item(L("Krátce", "Short"), Settings.length == .short) { Settings.length = .short }
        item(L("Normálně", "Normal"), Settings.length == .normal) { Settings.length = .normal }
        item(L("Podrobně", "Detailed"), Settings.length == .long) { Settings.length = .long }
        m.addItem(.separator())
        header("Model")
        item(L("Haiku – nejrychlejší", "Haiku – fastest"), Settings.model == "haiku") { Settings.model = "haiku" }
        item(L("Sonnet – vyvážený", "Sonnet – balanced"), Settings.model == "sonnet") { Settings.model = "sonnet" }
        item(L("Opus – nejdůkladnější", "Opus – most thorough"), Settings.model == "opus") { Settings.model = "opus" }
        m.addItem(.separator())
        header(L("Jazyk", "Language"))
        item("Čeština", Settings.language == "cs") { [weak self] in Settings.language = "cs"; self?.onLanguageChanged?() }
        item("English", Settings.language == "en") { [weak self] in Settings.language = "en"; self?.onLanguageChanged?() }
        m.addItem(.separator())
        item(L("Přednačítat další skladbu", "Prefetch next song"), Settings.prefetch) { Settings.prefetch.toggle() }
        item(L("Zkratka \(Settings.hotkeyLabel)", "Shortcut \(Settings.hotkeyLabel)"), Settings.hotkey) { [weak self] in
            Settings.hotkey.toggle(); self?.onHotkeyChanged?()
        }
        item(L("Změnit zkratku…", "Change shortcut…"), false) { [weak self] in
            (self?.view.window as? FactsPanel)?.dismiss()   // the panel floats above dialogs
            _ = ShortcutRecorder.run()
        }
        m.addItem(.separator())
        item(L("Smazat cache", "Clear cache"), false) { [weak self] in Store.clear(); self?.onCacheCleared?() }
        item(L("Ukončit SongFacts", "Quit SongFacts"), false) { NSApp.terminate(nil) }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: Rendering

    func render(_ state: State, artwork: NSImage?) {
        _ = view
        self.state = state
        refreshButton.title = L("Hledat znovu", "Search again")
        historyButton.title = L("Historie", "History")
        copyButton.toolTip = L("Kopírovat text", "Copy text")
        shareButton.toolTip = L("Sdílet", "Share")
        gearButton.toolTip = L("Nastavení", "Settings")

        // Header
        if let t = state.track {
            for v in [artworkView, titleLabel, subtitleLabel] as [NSView] { v.isHidden = false }
            titleLabel.stringValue = t.name
            subtitleLabel.stringValue = t.album.isEmpty ? t.artist : "\(t.artist) · \(t.album)"
            artworkView.image = artwork ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            artworkView.contentTintColor = .tertiaryLabelColor
        } else {
            for v in [artworkView, titleLabel, subtitleLabel] as [NSView] { v.isHidden = true }
        }

        // Body
        let s = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 8
        para.lineSpacing = 1.5
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]
        let recPara = NSMutableParagraphStyle()
        recPara.paragraphSpacing = 4
        recPara.headIndent = 14

        switch state {
        case .idle:
            s.append(NSAttributedString(string: L("V Apple Music teď nic nehraje.", "Nothing is playing in Apple Music."), attributes: dim))
        case .waiting:
            s.append(NSAttributedString(string: L("Za chvilku začnu hledat zajímavosti…", "I'll start looking for background info in a moment…"), attributes: dim))
        case .loading:
            s.append(NSAttributedString(string: L("Hledám zajímavosti na webu… (obvykle 30–90 s)", "Searching the web… (usually 30–90 s)"), attributes: dim))
        case .failed(_, let msg):
            s.append(NSAttributedString(string: L("Nepodařilo se: \(msg)", "Failed: \(msg)"), attributes: dim))
        case .loaded(_, let f):
            for sec in f.sections {
                if let h = sec.heading, !h.isEmpty {
                    s.append(NSAttributedString(string: h + "\n", attributes: bold))
                }
                // Collapse blank lines inside a section into normal paragraph breaks.
                let text = sec.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: #"\n\s*\n+"#, with: "\n", options: .regularExpression)
                guard !text.isEmpty else { continue }
                s.append(NSAttributedString(string: text + "\n", attributes: body))
            }
            if let recs = f.recommendations, !recs.isEmpty {
                s.append(NSAttributedString(string: L("Jestli se ti líbí:", "If you like it:") + "\n", attributes: bold))
                for (i, r) in recs.enumerated() {
                    s.append(NSAttributedString(string: "•  ", attributes: [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: recPara]))
                    s.append(NSAttributedString(string: r.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .paragraphStyle: recPara,
                        .link: URL(string: "songfacts://rec/\(i)")!,
                        .toolTip: L("Otevřít v Apple Music", "Open in Apple Music")]))
                    if let why = r.why, !why.isEmpty {
                        s.append(NSAttributedString(string: " – \(why)", attributes: [
                            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: recPara]))
                    }
                    s.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: recPara]))
                }
            }
        }
        // No trailing empty line at the bottom.
        while s.string.hasSuffix("\n") { s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1)) }
        textView.textStorage?.setAttributedString(s)

        let h = layout()
        view.setFrameSize(NSSize(width: Self.width, height: h))
        preferredContentSize = NSSize(width: Self.width, height: h)
        textView.scroll(.zero)
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

// MARK: - Non-activating panel (shows without stealing focus from the frontmost app)

final class FactsPanel: NSPanel {
    private var outsideClickMonitor: Any?

    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true

        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.masksToBounds = true
        contentView = bg
        content.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: bg.topAnchor),
            content.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
        ])
    }

    // Can take clicks/keys when the user interacts, but never activates the app.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var isShown: Bool { isVisible }

    /// Place under the status item button, keeping the top edge fixed.
    func place(size: NSSize, below button: NSStatusBarButton) {
        guard let bw = button.window else { return }
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (bw.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        var x = b.midX - size.width / 2
        x = min(max(x, screen.minX + 6), screen.maxX - size.width - 6)
        let y = b.minY - 6 - size.height
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    func resize(to size: NSSize) {
        let top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    func present() {
        orderFrontRegardless()   // visible, but not key: focus stays where it was
        if outsideClickMonitor == nil {
            // Clicks in other apps close the panel (mouse monitors need no permission).
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        orderOut(nil)
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    lazy var panel = FactsPanel(content: vc.view)
    let vc = FactsViewController()
    let runner = ClaudeRunner()
    let prefetcher = ClaudeRunner()
    var current: Track?
    var debounce: Timer?
    var autoCloseTimer: Timer?
    var artwork: [String: NSImage] = [:]
    /// Songs fetched ahead of time; written to history once they actually play.
    var prefetched: Set<String> = []
    var state: State = .idle { didSet { update() } }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        _ = panel
        vc.onRefresh = { [weak self] in self?.refresh() }
        vc.onLanguageChanged = { [weak self] in self?.languageChanged() }
        vc.onHotkeyChanged = { setHotKey(enabled: Settings.hotkey) }
        vc.onCacheCleared = { [weak self] in self?.prefetched.removeAll() }
        vc.songURL = { [weak self] in
            guard let t = self?.current else { return nil }
            return AppleCatalog.songCache[t.key]?.url
        }

        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        hotKeyAction = { [weak self] in self?.toggle() }
        setHotKey(enabled: Settings.hotkey)
        update()

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playerInfo(_:)),
            name: NSNotification.Name("com.apple.Music.playerInfo"), object: nil)

        // Music only notifies on changes, so ask once at launch (needs Automation permission).
        DispatchQueue.global().async {
            guard let t = MusicScript.currentTrack() else { return }
            DispatchQueue.main.async { if self.current == nil { self.trackChanged(t) } }
        }
    }

    @objc func playerInfo(_ n: Notification) {
        let info = n.userInfo ?? [:]
        let playing = (info["Player State"] as? String) == "Playing"
        let name = info["Name"] as? String ?? ""
        let artist = info["Artist"] as? String ?? ""
        let album = info["Album"] as? String ?? ""
        guard playing, !name.isEmpty, !artist.isEmpty else {
            // Paused / stopped: keep showing what we have, just stop pending work.
            if !playing { debounce?.invalidate() }
            return
        }
        trackChanged(Track(name: name, artist: artist, album: album))
    }

    func trackChanged(_ t: Track) {
        if t == current {
            // Resumed after pause: restart debounce if we never got facts.
            if case .waiting = state { scheduleSearch(t) }
            return
        }
        log("now playing: \(t.name) — \(t.artist)")
        current = t
        debounce?.invalidate()
        runner.cancel()
        loadArtwork(t)
        AppleCatalog.lookupSong(t) { _ in }   // share link (+ artwork fallback)

        if let cached = Store.load(t) {
            let wasPrefetched = prefetched.remove(t.key) != nil
            if wasPrefetched { Store.appendHistory(t, cached) }
            state = .loaded(t, cached)
            if Settings.autoOpen == .always || (wasPrefetched && Settings.autoOpen == .newOnly) { autoShow() }
            prefetchNext()
        } else if prefetcher.track == t {
            state = .loading(t)   // result arrives via prefetch completion
        } else {
            state = .waiting(t)
            scheduleSearch(t)
        }
    }

    func loadArtwork(_ t: Track) {
        guard artwork[t.key] == nil else { return }
        DispatchQueue.global().async {
            let img = MusicScript.currentArtwork()
            DispatchQueue.main.async {
                if let img = img {
                    self.setArtwork(img, for: t)
                } else {
                    AppleCatalog.lookupSong(t) { info in
                        guard let u = info.artworkURL else { return }
                        URLSession.shared.dataTask(with: u) { d, _, _ in
                            guard let d = d, let img = NSImage(data: d) else { return }
                            DispatchQueue.main.async { self.setArtwork(img, for: t) }
                        }.resume()
                    }
                }
            }
        }
    }

    func setArtwork(_ img: NSImage, for t: Track) {
        artwork[t.key] = img
        if current == t { update() }
    }

    func scheduleSearch(_ t: Track) {
        debounce?.invalidate()
        debounce = Timer.scheduledTimer(withTimeInterval: TimeInterval(Settings.debounceSeconds), repeats: false) { [weak self] _ in
            guard let self = self, self.current == t else { return }
            self.search(t)
        }
    }

    func search(_ t: Track) {
        state = .loading(t)
        log("searching: \(t.name) — \(t.artist)")
        runner.run(t) { [weak self] result in
            guard let self = self, self.current == t else { return }
            self.deliver(t, result)
        }
    }

    /// Show a fresh result for the current song.
    func deliver(_ t: Track, _ result: Result<Facts, Error>) {
        switch result {
        case .success(let f):
            Store.save(t, f)
            Store.appendHistory(t, f)
            state = .loaded(t, f)
            if Settings.autoOpen != .never { autoShow() }
            prefetchNext()
        case .failure(let e):
            log("failed: \(e.localizedDescription)")
            state = .failed(t, e.localizedDescription)
        }
    }

    func prefetchNext() {
        guard Settings.prefetch, !prefetcher.isBusy else { return }
        guard let cur = current else { return }
        DispatchQueue.global().async {
            if let next = MusicScript.nextTrack() {
                DispatchQueue.main.async { self.startPrefetch(next) }
            } else if !MusicScript.shuffleEnabled() {
                AppleCatalog.nextOnAlbum(cur) { next in
                    if let next = next, self.current == cur { self.startPrefetch(next) }
                }
            }
        }
    }

    func startPrefetch(_ next: Track) {
        guard Settings.prefetch, !prefetcher.isBusy, next != current else { return }
        if Store.load(next) != nil { log("next already cached: \(next.name)"); return }
        log("prefetching: \(next.name) — \(next.artist)")
        prefetcher.run(next) { [weak self] result in
            guard let self = self else { return }
            if self.current == next, case .loading(let t) = self.state, t == next, !self.runner.isBusy {
                self.deliver(next, result)   // it started playing while we were fetching
            } else if case .success(let f) = result {
                Store.save(next, f)
                self.prefetched.insert(next.key)
            }
        }
    }

    /// Show the current song in the newly selected language (cache, or a new search).
    func languageChanged() {
        guard let t = current else { update(); return }
        switch state {
        case .loaded, .failed, .loading:
            runner.cancel()
            if let cached = Store.load(t) { state = .loaded(t, cached) } else { search(t) }
        default:
            update()
        }
    }

    func refresh() {
        guard let t = current else { return }
        debounce?.invalidate()
        search(t)
    }

    func update() {
        let symbol: String
        switch state {
        case .idle, .loaded, .waiting: symbol = "music.note"
        case .loading: symbol = "ellipsis"
        case .failed: symbol = "exclamationmark.triangle"
        }
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Song Facts")
        img?.isTemplate = true
        statusItem.button?.image = img
        render()
        if panel.isShown { panel.resize(to: vc.preferredContentSize) }
    }

    func render() {
        vc.render(state, artwork: current.flatMap { artwork[$0.key] })
    }

    /// Show the popover without stealing focus; close it after a while unless the mouse is over it.
    func autoShow() {
        guard let b = statusItem.button, b.window != nil else { return }
        if !panel.isShown { showPanel(b) }
        if Settings.autoCloseSeconds > 0 { scheduleAutoClose(TimeInterval(Settings.autoCloseSeconds)) }
    }

    func scheduleAutoClose(_ delay: TimeInterval) {
        autoCloseTimer?.invalidate()
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self, self.panel.isShown else { return }
            if let w = self.vc.view.window, NSMouseInRect(NSEvent.mouseLocation, w.frame, false) {
                self.scheduleAutoClose(5)   // user is reading — wait
            } else {
                self.panel.dismiss()
            }
        }
    }

    @objc func toggle() {
        autoCloseTimer?.invalidate()   // manual interaction: no auto-close
        if panel.isShown {
            panel.dismiss()
        } else if let b = statusItem.button {
            showPanel(b)
        }
    }

    func showPanel(_ b: NSStatusBarButton) {
        render()
        panel.place(size: vc.preferredContentSize, below: b)
        panel.present()
    }
}

// CLI test mode: SongFacts --test "Name|Artist|Album"  → prints facts JSON and exits.
if let i = CommandLine.arguments.firstIndex(of: "--test"), i + 1 < CommandLine.arguments.count {
    let p = CommandLine.arguments[i + 1].components(separatedBy: "|")
    let t = Track(name: p[0], artist: p.count > 1 ? p[1] : "", album: p.count > 2 ? p[2] : "")
    try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let runner = ClaudeRunner()
    runner.run(t) { r in
        switch r {
        case .success(let f):
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            print(String(data: try! enc.encode(f), encoding: .utf8)!)
            exit(0)
        case .failure(let e):
            print("ERROR: \(e.localizedDescription)"); exit(1)
        }
    }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
