import XCTest
@testable import MacRemoteKit

final class LegalTests: XCTestCase {
    func testEveryDocumentExistsInEveryLanguage() throws {
        let bundle = KitLocalization.bundle
        for document in LegalDocument.allCases {
            for language in ["en", "de", "es"] {
                let url = try XCTUnwrap(bundle.url(forResource: document.rawValue, withExtension: "md", subdirectory: nil, localization: language),
                                        "\(document.rawValue).md missing for \(language)")
                let text = try String(contentsOf: url, encoding: .utf8)
                let blocks = LegalDocument.blocks(of: text)
                guard case .heading(1, _)? = blocks.first else {
                    return XCTFail("\(document.rawValue).md [\(language)] must start with a title")
                }
                XCTAssertGreaterThan(blocks.count, 10, "\(document.rawValue).md [\(language)] looks incomplete")
            }
        }
    }

    func testBlocks() {
        let blocks = LegalDocument.blocks(of: "# Title\n\nText with **bold**.\n- One\n## Part\n")
        XCTAssertEqual(blocks, [.heading(level: 1, text: "Title"), .paragraph("Text with **bold**."),
                                .bullet("One"), .heading(level: 2, text: "Part")])
    }

    func testConsentFollowsTheCurrentVersion() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "legal.acceptedVersion")
        defer { defaults.set(saved, forKey: "legal.acceptedVersion") }
        defaults.set(LegalConsent.currentVersion - 1, forKey: "legal.acceptedVersion")
        XCTAssertFalse(LegalConsent.isAccepted)
        LegalConsent.accept()
        XCTAssertTrue(LegalConsent.isAccepted)
    }
}
