// SongFacts — menu bar app showing background info about the song playing in Apple Music.
// Build: ./build.sh

import AppKit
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

struct Facts: Codable {
    struct Section: Codable {
        let heading: String?
        let text: String
    }
    let sections: [Section]
    let recommendations: [String]?
}

enum State {
    case idle                    // nothing playing
    case waiting(Track)          // debounce before searching
    case loading(Track)
    case loaded(Track, Facts)
    case failed(Track, String)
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
    Good Night, Day je úvodní skladba alba Orphée od Jóhanna Jóhannssona (Deutsche Grammophon, 2016) – \
    jeho autorské album, ne soundtrack. Inspirací byl mýtus o Orfeově cestě do podsvětí a Ovidiovy Proměny. \
    Na violoncello na něm hraje Hildur Guðnadóttir – ta později složila hudbu k Černobylu a získala Oscara za Jokera.

    Proč si to spojuješ s Arrivalem: Jóhannsson složil hudbu k Arrival (2016) – stejný rok jako Orphée, \
    velmi podobný zvuk, smyčce, melancholie. Ale nejslavnější skladba z Arrivalu (ta na začátku a konci filmu) \
    není od něj – je to On the Nature of Daylight od Maxe Richtera. Má velmi podobnou atmosféru, takže se to snadno splete.

    Jestli se ti líbí, z Jóhannssona doporučuju i The Theory of Everything, Sicario a album Englabörn.
    \"\"\"

    Odpověz POUZE validním JSON objektem, bez dalšího textu a bez ``` bloků, v tomto tvaru:
    {"sections": [{"heading": null nebo krátký nadpis končící dvojtečkou, "text": "odstavec"}], \
    "recommendations": ["dílo – krátké proč", ...]}
    První sekce má heading null. Doporučení dej jen do pole recommendations, ne do sekcí.
    """
}

// MARK: - Claude runner

final class ClaudeRunner {
    private var process: Process?

    func cancel() {
        if let p = process, p.isRunning {
            log("cancelling running claude")
            p.terminate()
        }
        process = nil
    }

    func run(_ track: Track, completion: @escaping (Result<Facts, Error>) -> Void) {
        cancel()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = [
            "-p", buildPrompt(track),
            "--model", Settings.model,
            "--allowedTools", "WebSearch,WebFetch",
            "--strict-mcp-config",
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

// MARK: - Cache & history

enum Store {
    /// Language is part of the cache key (Czech keeps the plain key for backward compatibility).
    static func file(_ t: Track) -> URL {
        let suffix = Settings.language == "cs" ? "" : "-\(Settings.language)"
        return cacheDir.appendingPathComponent("\(t.key)\(suffix).json")
    }
    static func load(_ t: Track) -> Facts? {
        let url = file(t)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Facts.self, from: data)
    }

    static func save(_ t: Track, _ f: Facts) {
        let url = file(t)
        if let data = try? JSONEncoder().encode(f) { try? data.write(to: url) }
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
            md += "**\(L("Jestli se ti líbí:", "If you like it:"))**\n" + r.map { "- \($0)" }.joined(separator: "\n") + "\n"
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

final class FactsViewController: NSViewController {
    let textView = NSTextView()
    let scroll = NSScrollView()
    let refreshButton = NSButton(title: "", target: nil, action: nil)
    let historyButton = NSButton(title: "", target: nil, action: nil)
    let quitButton = NSButton(title: "", target: nil, action: nil)
    var onRefresh: (() -> Void)?
    var onHistory: (() -> Void)?
    var onLanguageChanged: (() -> Void)?

    static let width: CGFloat = 400
    static let maxTextHeight: CGFloat = 520

    override func loadView() {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.frame = NSRect(x: 0, y: 0, width: Self.width, height: 100)
        textView.autoresizingMask = [.width]

        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let refresh = refreshButton, history = historyButton, quit = quitButton
        refresh.target = self; refresh.action = #selector(refreshTapped)
        history.target = self; history.action = #selector(historyTapped)
        quit.target = NSApp; quit.action = #selector(NSApplication.terminate(_:))
        let gear = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!,
                            target: self, action: #selector(settingsTapped(_:)))
        for b in [refresh, history, quit, gear] { b.bezelStyle = .rounded; b.controlSize = .small }
        let spacer = NSView()
        let bar = NSStackView(views: [refresh, history, spacer, gear, quit])
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 10, right: 12)
        bar.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        root.addSubview(scroll)
        root.addSubview(sep)
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sep.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            sep.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: sep.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    @objc func refreshTapped() { onRefresh?() }
    @objc func historyTapped() { onHistory?() }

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
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func render(_ state: State) {
        _ = view
        refreshButton.title = L("Hledat znovu", "Search again")
        historyButton.title = L("Historie", "History")
        quitButton.title = L("Ukončit", "Quit")
        let s = NSMutableAttributedString()
        let bodyFont = NSFont.systemFont(ofSize: 13)
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 8
        para.lineSpacing = 1.5
        let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]

        func header(_ t: Track) {
            s.append(NSAttributedString(string: "\(t.name) — \(t.artist)\n",
                attributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]))
            if !t.album.isEmpty { s.append(NSAttributedString(string: "\(t.album)\n", attributes: dim)) }
            s.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)]))
        }

        switch state {
        case .idle:
            s.append(NSAttributedString(string: L("V Apple Music teď nic nehraje.", "Nothing is playing in Apple Music."), attributes: dim))
        case .waiting(let t):
            header(t)
            s.append(NSAttributedString(string: L("Za chvilku začnu hledat zajímavosti…", "I'll start looking for background info in a moment…"), attributes: dim))
        case .loading(let t):
            header(t)
            s.append(NSAttributedString(string: L("Hledám zajímavosti na webu… (obvykle 30–90 s)", "Searching the web… (usually 30–90 s)"), attributes: dim))
        case .failed(let t, let msg):
            header(t)
            s.append(NSAttributedString(string: L("Nepodařilo se: \(msg)", "Failed: \(msg)"), attributes: dim))
        case .loaded(let t, let f):
            header(t)
            for sec in f.sections {
                if let h = sec.heading, !h.isEmpty {
                    s.append(NSAttributedString(string: h + "\n", attributes: bold))
                }
                s.append(NSAttributedString(string: sec.text + "\n", attributes: body))
            }
            if let r = f.recommendations, !r.isEmpty {
                s.append(NSAttributedString(string: L("Jestli se ti líbí:", "If you like it:") + "\n", attributes: bold))
                s.append(NSAttributedString(string: r.map { "•  \($0)" }.joined(separator: "\n") + "\n", attributes: body))
            }
        }
        textView.textStorage?.setAttributedString(s)

        // Size popover to content, capped.
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            tc.containerSize = NSSize(width: Self.width - 28, height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + textView.textContainerInset.height * 2
            let textH = min(max(h, 60), Self.maxTextHeight)
            preferredContentSize = NSSize(width: Self.width, height: textH + 46)
        }
        textView.scroll(.zero)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let popover = NSPopover()
    let vc = FactsViewController()
    let runner = ClaudeRunner()
    var current: Track?
    var debounce: Timer?
    var autoCloseTimer: Timer?
    var state: State = .idle { didSet { update() } }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        popover.behavior = .transient
        popover.contentViewController = vc
        vc.onRefresh = { [weak self] in self?.refresh() }
        vc.onHistory = { NSWorkspace.shared.open(historyFile) }
        vc.onLanguageChanged = { [weak self] in self?.languageChanged() }

        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        update()

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playerInfo(_:)),
            name: NSNotification.Name("com.apple.Music.playerInfo"), object: nil)

        readInitialTrack()
    }

    /// Music only notifies on changes, so ask once at launch (needs Automation permission).
    func readInitialTrack() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first != nil else { return }
        let src = """
        tell application "Music"
            if player state is playing then
                return (name of current track) & "\\n" & (artist of current track) & "\\n" & (album of current track)
            end if
        end tell
        return ""
        """
        DispatchQueue.global().async {
            var err: NSDictionary?
            let out = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue ?? ""
            let parts = out.components(separatedBy: "\n")
            guard parts.count == 3 else { return }
            DispatchQueue.main.async {
                if self.current == nil { self.trackChanged(Track(name: parts[0], artist: parts[1], album: parts[2])) }
            }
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
        if let cached = Store.load(t) {
            state = .loaded(t, cached)
            if Settings.autoOpen == .always { autoShow() }
        } else {
            state = .waiting(t)
            scheduleSearch(t)
        }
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
            switch result {
            case .success(let f):
                Store.save(t, f)
                Store.appendHistory(t, f)
                self.state = .loaded(t, f)
                if Settings.autoOpen != .never { self.autoShow() }
            case .failure(let e):
                log("failed: \(e.localizedDescription)")
                self.state = .failed(t, e.localizedDescription)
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
        case .idle, .loaded: symbol = "music.note"
        case .waiting: symbol = "music.note"
        case .loading: symbol = "ellipsis"
        case .failed: symbol = "exclamationmark.triangle"
        }
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Song Facts")
        img?.isTemplate = true
        statusItem.button?.image = img
        vc.render(state)
        if popover.isShown { popover.contentSize = vc.preferredContentSize }
    }

    /// Show the popover without stealing focus; close it after a while unless the mouse is over it.
    func autoShow() {
        guard let b = statusItem.button, b.window != nil else { return }
        if !popover.isShown {
            vc.render(state)
            popover.contentSize = vc.preferredContentSize
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        }
        if Settings.autoCloseSeconds > 0 { scheduleAutoClose(TimeInterval(Settings.autoCloseSeconds)) }
    }

    func scheduleAutoClose(_ delay: TimeInterval) {
        autoCloseTimer?.invalidate()
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self, self.popover.isShown else { return }
            if let w = self.vc.view.window, NSMouseInRect(NSEvent.mouseLocation, w.frame, false) {
                self.scheduleAutoClose(5)   // user is reading — wait
            } else {
                self.popover.performClose(nil)
            }
        }
    }

    @objc func toggle() {
        autoCloseTimer?.invalidate()   // manual interaction: no auto-close
        if popover.isShown {
            popover.performClose(nil)
        } else if let b = statusItem.button {
            vc.render(state)
            popover.contentSize = vc.preferredContentSize
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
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
