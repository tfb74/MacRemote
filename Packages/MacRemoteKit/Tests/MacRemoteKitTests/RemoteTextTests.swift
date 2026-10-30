import XCTest
@testable import MacRemoteKit

final class RemoteTextTests: XCTestCase {
    func testModuleBundleLocalizations() throws {
        let bundle = KitLocalization.bundle
        let langs = Set(bundle.localizations)
        for lang in ["de", "en", "es"] {
            XCTAssertTrue(langs.contains(lang), "missing \(lang) in \(langs)")
        }
        let key = "No iCloud account signed in."
        var texts: [String: String] = [:]
        for lang in ["de", "en", "es"] {
            let path = try XCTUnwrap(bundle.path(forResource: lang, ofType: "lproj"), "no \(lang).lproj")
            let langBundle = try XCTUnwrap(Bundle(path: path))
            let text = langBundle.localizedString(forKey: key, value: "<<missing>>", table: nil)
            XCTAssertFalse(text.isEmpty)
            XCTAssertNotEqual(text, "<<missing>>", "\(lang) has no entry")
            texts[lang] = text
        }
        XCTAssertEqual(Set(texts.values).count, 3, "texts must differ per language: \(texts)")
        XCTAssertEqual(texts["de"], "Kein iCloud-Account angemeldet.")
    }
}
