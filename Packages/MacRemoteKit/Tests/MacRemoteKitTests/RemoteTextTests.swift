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

    // MARK: Fixtures

    private static let allReasons: [DenialReason] = [
        .pairingCodeMissing, .wrongCode, .codeReused, .lockedOut(minutes: 4), .pairingBusy,
        .pairingTimedOut, .rejectedOnMac, .deviceIDTaken, .notPaired, .sessionExpired, .macNotReady,
        .unknown("somethingNew"),
    ]
    private static let allNotices: [HostNotice] = [
        .captureNotPermitted, .captureFailed(detail: "Kein Display"), .fileSavedOnMac(name: "a.pdf"),
        .hostWindowsLocalOnly, .unknown("somethingNew"),
    ]

    private func langBundle(_ lang: String) throws -> Bundle {
        let path = try XCTUnwrap(KitLocalization.bundle.path(forResource: lang, ofType: "lproj"), "no \(lang).lproj")
        return try XCTUnwrap(Bundle(path: path))
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try MessageCoder.encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Codable

    func testRoundTripOfAllCases() throws {
        for reason in Self.allReasons {
            let data = try MessageCoder.encode(reason)
            XCTAssertEqual(try MessageCoder.decode(DenialReason.self, from: data), reason)
        }
        for notice in Self.allNotices {
            let data = try MessageCoder.encode(notice)
            XCTAssertEqual(try MessageCoder.decode(HostNotice.self, from: data), notice)
        }
    }

    func testFlatWireFormat() throws {
        let locked = try json(DenialReason.lockedOut(minutes: 4))
        XCTAssertEqual(locked["id"] as? String, "lockedOut")
        XCTAssertEqual(locked["minutes"] as? Int, 4)
        XCTAssertEqual(try json(DenialReason.wrongCode)["id"] as? String, "wrongCode")
        let saved = try json(HostNotice.fileSavedOnMac(name: "a.pdf"))
        XCTAssertEqual(saved["id"] as? String, "fileSavedOnMac")
        XCTAssertEqual(saved["name"] as? String, "a.pdf")
    }

    func testUnknownIDDecodesToUnknown() throws {
        let reason = try MessageCoder.decode(DenialReason.self, from: Data(#"{"id":"fromTheFuture","extra":1}"#.utf8))
        XCTAssertEqual(reason, .unknown("fromTheFuture"))
        let notice = try MessageCoder.decode(HostNotice.self, from: Data(#"{"id":"fromTheFuture"}"#.utf8))
        XCTAssertEqual(notice, .unknown("fromTheFuture"))
        // A known id with missing arguments must not fail either.
        let broken = try MessageCoder.decode(DenialReason.self, from: Data(#"{"id":"lockedOut"}"#.utf8))
        XCTAssertEqual(broken, .unknown("lockedOut"))
    }

    // MARK: Compatibility with messages of older versions

    func testOldFormatDecodesWithNilKey() throws {
        let denied = try MessageCoder.decode(SignalMessage.self, from: Data(#"{"denied":{"reason":"Falscher Code."}}"#.utf8))
        XCTAssertEqual(denied, .denied(reason: "Falscher Code.", key: nil))
        let notice = try MessageCoder.decode(ControlMessage.self, from: Data(#"{"notice":{"_0":"Hinweis"}}"#.utf8))
        XCTAssertEqual(notice, .notice("Hinweis", key: nil))
        let info = try MessageCoder.decode(ControlMessage.self, from: Data(#"{"info":{"_0":"Info"}}"#.utf8))
        XCTAssertEqual(info, .info("Info", key: nil))
    }

    func testNilKeyIsNotWritten() throws {
        let data = try MessageCoder.encode(SignalMessage.denied(reason: "x"))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"denied":{"reason":"x"}}"#)
    }

    /// Copies of today's enums (before the key field): an old peer must still read new messages.
    private enum LegacySignalMessage: Codable, Equatable {
        case denied(reason: String)
        case bye
    }
    private enum LegacyControlMessage: Codable, Equatable {
        case notice(String)
        case info(String)
    }

    func testLegacyDecodersReadNewMessages() throws {
        let denied = try MessageCoder.encode(SignalMessage.denied(reason: "Wrong code.", key: .lockedOut(minutes: 3)))
        XCTAssertEqual(try MessageCoder.decode(LegacySignalMessage.self, from: denied), .denied(reason: "Wrong code."))
        let notice = try MessageCoder.encode(ControlMessage.notice("N", key: .captureFailed(detail: "d")))
        XCTAssertEqual(try MessageCoder.decode(LegacyControlMessage.self, from: notice), .notice("N"))
        let info = try MessageCoder.encode(ControlMessage.info("I", key: .fileSavedOnMac(name: "a")))
        XCTAssertEqual(try MessageCoder.decode(LegacyControlMessage.self, from: info), .info("I"))
    }

    // MARK: Texts

    func testEveryKeyHasTextInEveryLanguage() throws {
        for lang in ["en", "de", "es"] {
            let bundle = try langBundle(lang)
            for reason in Self.allReasons {
                if case .unknown = reason { continue }
                let text = reason.text(in: bundle)
                XCTAssertFalse(text.isEmpty, "\(reason) \(lang)")
                XCTAssertFalse(text.contains("%"), "unresolved placeholder in \(text)")
                XCTAssertFalse(text.hasPrefix("Too many") && lang != "en", "\(lang) fell back to English: \(text)")
            }
            for notice in Self.allNotices {
                if case .unknown = notice { continue }
                let text = notice.text(in: bundle)
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.contains("%"), "unresolved placeholder in \(text)")
            }
        }
    }

    func testGermanTextsAreWordForWord() throws {
        let de = try langBundle("de")
        XCTAssertEqual(DenialReason.pairingCodeMissing.text(in: de), "Zum Koppeln bitte den Code aus der Authenticator-App eingeben.")
        XCTAssertEqual(DenialReason.wrongCode.text(in: de), "Falscher Code.")
        XCTAssertEqual(DenialReason.codeReused.text(in: de), "Dieser Code wurde schon benutzt. Bitte den nächsten abwarten.")
        XCTAssertEqual(DenialReason.pairingBusy.text(in: de), "Am Mac wartet schon eine Kopplung. Bitte gleich noch einmal versuchen.")
        XCTAssertEqual(DenialReason.pairingTimedOut.text(in: de), "Zeit für die Kopplung abgelaufen.")
        XCTAssertEqual(DenialReason.rejectedOnMac.text(in: de), "Am Mac abgelehnt.")
        XCTAssertEqual(DenialReason.deviceIDTaken.text(in: de), "Diese Geräte-ID ist am Mac schon mit einem anderen Gerät gekoppelt.")
        XCTAssertEqual(DenialReason.notPaired.text(in: de), "Dieses Gerät ist nicht (mehr) mit dem Mac gekoppelt.")
        XCTAssertEqual(DenialReason.sessionExpired.text(in: de), "Sitzung abgelaufen. Bitte den Code neu eingeben.")
        XCTAssertEqual(DenialReason.macNotReady.text(in: de), "Mac nicht bereit.")
        XCTAssertEqual(HostNotice.captureNotPermitted.text(in: de),
                       "Der Mac hat MacRemote noch keine Bildschirmaufnahme erlaubt (Systemeinstellungen → Datenschutz).")
        XCTAssertEqual(HostNotice.captureFailed(detail: "X").text(in: de), "Bildschirmaufnahme am Mac fehlgeschlagen: X")
        XCTAssertEqual(HostNotice.fileSavedOnMac(name: "a.pdf").text(in: de), "„a.pdf“ liegt am Mac in Downloads › MacRemote.")
    }

    func testLockoutPluralPerLanguage() throws {
        let expected: [String: (String, String)] = [
            "en": ("1 minute", "2 minutes"),
            "de": ("1 Minute", "2 Minuten"),
            "es": ("1 minuto", "2 minutos"),
        ]
        for (lang, (one, other)) in expected {
            let bundle = try langBundle(lang)
            XCTAssertTrue(DenialReason.lockedOut(minutes: 1).text(in: bundle).contains(one), "\(lang) singular")
            XCTAssertTrue(DenialReason.lockedOut(minutes: 2).text(in: bundle).contains(other), "\(lang) plural")
            XCTAssertFalse(DenialReason.lockedOut(minutes: 1).text(in: bundle).contains(other), "\(lang) singular is plural")
        }
        XCTAssertEqual(DenialReason.lockedOut(minutes: 2).text(in: try langBundle("de")),
                       "Zu viele Fehlversuche. Bitte 2 Minuten warten.")
        XCTAssertEqual(DenialReason.lockedOut(minutes: 1).text(in: try langBundle("de")),
                       "Zu viele Fehlversuche. Bitte 1 Minute warten.")
    }

    func testSpanishDiffersFromEnglishAndGerman() throws {
        let en = try langBundle("en"), de = try langBundle("de"), es = try langBundle("es")
        for reason in Self.allReasons {
            if case .unknown = reason { continue }
            let texts = Set([reason.text(in: en), reason.text(in: de), reason.text(in: es)])
            XCTAssertEqual(texts.count, 3, "\(reason): \(texts)")
        }
    }

    func testDisplayTextPrefersKey() {
        XCTAssertEqual(DenialReason?.some(.wrongCode).displayText(fallback: "fallback"), DenialReason.wrongCode.text)
        XCTAssertEqual(DenialReason?.some(.unknown("x")).displayText(fallback: "fallback"), "fallback")
        XCTAssertEqual(DenialReason?.none.displayText(fallback: "fallback"), "fallback")
        XCTAssertEqual(HostNotice?.some(.captureNotPermitted).displayText(fallback: "fallback"), HostNotice.captureNotPermitted.text)
        XCTAssertEqual(HostNotice?.some(.unknown("x")).displayText(fallback: "fallback"), "fallback")
        XCTAssertEqual(HostNotice?.none.displayText(fallback: "fallback"), "fallback")
    }

    // MARK: Kit texts outside the protocol keys

    func testPairingErrorPrefersKeyOverFallback() {
        let keyed = RelayMailbox.PairingError.denied(.wrongCode, fallback: "Falscher Code.")
        XCTAssertEqual(keyed.errorDescription, DenialReason.wrongCode.text)
        let unknown = RelayMailbox.PairingError.denied(.unknown("fromTheFuture"), fallback: "Texto del Mac")
        XCTAssertEqual(unknown.errorDescription, "Texto del Mac")
        let old = RelayMailbox.PairingError.denied(nil, fallback: "Texto del Mac")
        XCTAssertEqual(old.errorDescription, "Texto del Mac")
    }

    func testOtherKitErrorsHaveText() {
        let errors: [LocalizedError] = [
            RelayMailbox.PairingError.unknownMac, RelayMailbox.PairingError.timeout, RelayMailbox.PairingError.unavailable,
            CloudflareTurn.TurnError.missingCredentials, CloudflareTurn.TurnError.http(403, "denied"),
            CloudflareTurn.TurnError.unexpectedResponse,
        ]
        for error in errors {
            let text = error.errorDescription ?? ""
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("%"), text)
        }
        XCTAssertTrue((CloudflareTurn.TurnError.http(403, "denied").errorDescription ?? "").contains("403"))
    }

    func testIncomingFileNameIsSanitizedWithLocalizedFallback() {
        XCTAssertEqual(FileNames.safeIncomingName("../a:b.txt"), "a_b.txt")
        let fallback = FileNames.safeIncomingName("")
        // Follows the language of the process (the test machine may be German).
        XCTAssertTrue(["File", "Datei", "Archivo"].contains(fallback), fallback)
    }

    func testIncomingFileNameLosesBidiAndInvisibleCharacters() {
        XCTAssertEqual(FileNames.safeIncomingName("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(FileNames.safeIncomingName("a\u{200B}b\u{FEFF}\u{2066}.txt"), "ab.txt")
        XCTAssertEqual(FileNames.safeIncomingName("a\u{0007}b.txt"), "ab.txt")
        XCTAssertEqual(FileNames.safeIncomingName("Bericht für Jörg.pdf"), "Bericht für Jörg.pdf")
    }
}
