import XCTest

/// Checks all String Catalogs (JSON) and Swift sources of the repo. See docs/DECISIONS.md D23.
final class CatalogTests: XCTestCase {
    static let languages = ["de", "es"]

    /// Files not yet migrated to English literals (German umlauts / ß / „ in string literals).
    /// Every localization task shrinks this list; T10 leaves it empty.
    static let germanLiteralExceptions: Set<String> = [
        "MacHost/AuthenticatorSetupView.swift",
        "MacHost/HostController.swift",
        "MacHost/SessionIndicator.swift",
        "MacHost/SettingsView.swift",
        "MacHost/WelcomeWindow.swift",
        "Packages/MacRemoteKit/Sources/MacRemoteKit/Relay/RelayMailbox.swift",
        "Packages/MacRemoteKit/Sources/MacRemoteKit/Transport/FileTransfer.swift",
        "RemoteClient/GestureHelpView.swift",
        "RemoteClient/RemoteClientApp.swift",
        "RemoteClient/SessionController.swift",
        "RemoteClient/SessionView.swift",
    ]

    // MARK: Paths

    static var repoRoot: URL {
        // <root>/Packages/MacRemoteKit/Tests/LocalizationTests/CatalogTests.swift
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    static let roots = ["MacHost", "RemoteClient", "Packages/MacRemoteKit/Sources"]

    static func files(withExtension ext: String) -> [URL] {
        var result: [URL] = []
        for root in roots {
            let dir = repoRoot.appendingPathComponent(root)
            guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in en where url.pathExtension == ext { result.append(url) }
        }
        return result.sorted { $0.path < $1.path }
    }

    static func relative(_ url: URL) -> String {
        String(url.path.dropFirst(repoRoot.path.count + 1))
    }

    // MARK: Catalog checks

    /// All (state, value) pairs below a localization, including plural/device variations.
    static func units(in node: Any) -> [(state: String?, value: String)] {
        guard let dict = node as? [String: Any] else { return [] }
        var out: [(String?, String)] = []
        if let unit = dict["stringUnit"] as? [String: Any] {
            out.append((unit["state"] as? String, unit["value"] as? String ?? ""))
        }
        if let variations = dict["variations"] as? [String: Any] {
            for (_, kind) in variations {
                guard let cases = kind as? [String: Any] else { continue }
                for (_, variant) in cases { out += units(in: variant) }
            }
        }
        if let subs = dict["substitutions"] as? [String: Any] {
            for (_, sub) in subs { out += units(in: sub) }
        }
        return out
    }

    /// Normalized format specifiers (positional index dropped, `%%` ignored), sorted.
    static func placeholders(_ s: String) -> [String] {
        let pattern = #"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfeEgGcCsSaAp])"#
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            // Skip literal "%%"
            if m.range.location > 0, ns.substring(with: NSRange(location: m.range.location - 1, length: 1)) == "%" { return nil }
            let spec = ns.substring(with: m.range(at: 1))
            return ["d", "D", "i", "u", "U"].contains(spec) ? "int" : spec
        }.sorted()
    }

    func testCatalogsAreCompleteAndConsistent() throws {
        let catalogs = Self.files(withExtension: "xcstrings")
        XCTAssertGreaterThanOrEqual(catalogs.count, 5, "expected the app/Kit catalogs, found \(catalogs.map(Self.relative))")
        var needsReview: [String: Int] = [:]

        for url in catalogs {
            let name = Self.relative(url)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            let root = try XCTUnwrap(json, "\(name): not a JSON object")
            XCTAssertEqual(root["sourceLanguage"] as? String, "en", "\(name): sourceLanguage")
            let strings = root["strings"] as? [String: Any] ?? [:]

            for (key, entryAny) in strings {
                let entry = entryAny as? [String: Any] ?? [:]
                if entry["shouldTranslate"] as? Bool == false { continue }
                let locs = entry["localizations"] as? [String: Any] ?? [:]

                for lang in Self.languages {
                    guard let loc = locs[lang] else {
                        XCTFail("\(name): \"\(key)\" has no \(lang) translation"); continue
                    }
                    let units = Self.units(in: loc)
                    if units.isEmpty { XCTFail("\(name): \"\(key)\" [\(lang)] has no value") }
                    for u in units {
                        if u.value.isEmpty { XCTFail("\(name): \"\(key)\" [\(lang)] has an empty value") }
                        if u.state == "new" || u.state == "stale" {
                            XCTFail("\(name): \"\(key)\" [\(lang)] state is \(u.state!)")
                        }
                        if u.state == "needs_review" { needsReview[lang, default: 0] += 1 }
                    }
                }

                // English: implicit (key is the source) or explicit and non-empty.
                var perLang: [String: [String]] = [:]
                for lang in ["en"] + Self.languages {
                    guard let loc = locs[lang] else { continue }
                    let units = Self.units(in: loc)
                    if lang == "en" {
                        for u in units where u.value.isEmpty { XCTFail("\(name): \"\(key)\" [en] has an empty value") }
                        for u in units where u.state == "new" || u.state == "stale" {
                            XCTFail("\(name): \"\(key)\" [en] state is \(u.state!)")
                        }
                    }
                    // Union over variants: a plural variant may omit the number ("1 minute").
                    perLang[lang] = Array(Set(units.flatMap { Self.placeholders($0.value) }))
                        .sorted()
                }
                let reference = perLang["en"] ?? Array(Set(Self.placeholders(key))).sorted()
                for lang in Self.languages {
                    if let got = perLang[lang], got != reference {
                        XCTFail("\(name): \"\(key)\" placeholders differ: en \(reference) vs \(lang) \(got)")
                    }
                }
            }
        }
        // Info only, not a failure.
        print("CatalogTests: needs_review entries – " + Self.languages.map { "\($0): \(needsReview[$0] ?? 0)" }.joined(separator: ", "))
    }

    // MARK: German literal lint

    /// Returns the string-literal text of `source` with comments removed, skipping `Log.` lines.
    static func literalsWithGerman(in source: String) -> [(line: Int, text: String)] {
        let forbidden = Set("äöüÄÖÜß„")
        var hits: [(Int, String)] = []
        var inBlockComment = false
        var inMultilineString = false
        for (index, line) in source.components(separatedBy: "\n").enumerated() {
            let chars = Array(line)
            var i = 0
            var inString = false
            var literal = ""
            let skipLine = line.contains("Log.")
            var found = false
            while i < chars.count {
                let c = chars[i]
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                if inBlockComment {
                    if c == "*", next == "/" { inBlockComment = false; i += 2; continue }
                    i += 1; continue
                }
                if inMultilineString {
                    if c == "\"", i + 2 < chars.count, chars[i + 1] == "\"", chars[i + 2] == "\"" {
                        inMultilineString = false; i += 3; continue
                    }
                    if forbidden.contains(c) { found = true; literal.append(c) }
                    i += 1; continue
                }
                if inString {
                    if c == "\\" { i += 2; continue }
                    if c == "\"" { inString = false; i += 1; continue }
                    if forbidden.contains(c) { found = true; literal.append(c) }
                    i += 1; continue
                }
                if c == "/", next == "/" { break }
                if c == "/", next == "*" { inBlockComment = true; i += 2; continue }
                if c == "\"" {
                    if i + 2 < chars.count, chars[i + 1] == "\"", chars[i + 2] == "\"" {
                        inMultilineString = true; i += 3; continue
                    }
                    inString = true
                }
                i += 1
            }
            if found && !skipLine { hits.append((index + 1, line.trimmingCharacters(in: .whitespaces))) }
        }
        return hits
    }

    func testNoGermanLiteralsInSources() throws {
        var offenders: [String: [(line: Int, text: String)]] = [:]
        for url in Self.files(withExtension: "swift") {
            let source = try String(contentsOf: url, encoding: .utf8)
            let hits = Self.literalsWithGerman(in: source)
            if !hits.isEmpty { offenders[Self.relative(url)] = hits }
        }
        for (file, hits) in offenders.sorted(by: { $0.key < $1.key }) where !Self.germanLiteralExceptions.contains(file) {
            for h in hits { XCTFail("\(file):\(h.line): German literal: \(h.text)") }
        }
        let stale = Self.germanLiteralExceptions.subtracting(offenders.keys)
        XCTAssertTrue(stale.isEmpty, "Exception list contains files without German literals (remove them): \(stale.sorted())")
    }

    func testLintDetectsGermanLiteralButIgnoresCommentsLogsAndEnglishQuotes() {
        let source = """
        // Größe im Kommentar
        let a = "Schließen"
        Log.app.info("Größe")
        let b = "“quoted” text" // Übergröße
        /* Ärger
           ß */
        let c = "„"
        """
        let hits = Self.literalsWithGerman(in: source).map(\.line)
        XCTAssertEqual(hits, [2, 7])
    }
}
