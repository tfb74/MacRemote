import Foundation
import SwiftUI

/// Terms of use and privacy policy, shipped as Markdown per language in the Kit's resources (D26).
public enum LegalDocument: String, CaseIterable, Identifiable, Sendable {
    case terms = "Terms"
    case privacy = "Privacy"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .terms: return String(localized: "Terms of Use", bundle: KitLocalization.bundle, comment: "Title of the legal terms document.")
        case .privacy: return String(localized: "Privacy Policy", bundle: KitLocalization.bundle, comment: "Title of the privacy policy document.")
        }
    }

    /// The text in the app's language; English if the language has none.
    public var markdown: String {
        let bundle = KitLocalization.bundle
        let url = bundle.url(forResource: rawValue, withExtension: "md")
            ?? bundle.url(forResource: rawValue, withExtension: "md", subdirectory: nil, localization: "en")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// The small subset of Markdown the documents use: headings, bullets, paragraphs, inline styles.
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case bullet(String)
        case paragraph(String)
    }

    static func blocks(of markdown: String) -> [Block] {
        markdown.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return nil }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                return .heading(level: level, text: line.dropFirst(level).trimmingCharacters(in: .whitespaces))
            }
            if line.hasPrefix("- ") { return .bullet(String(line.dropFirst(2))) }
            return .paragraph(line)
        }
    }
}

/// Which version of the documents the user agreed to on this device.
public enum LegalConsent {
    /// Raise when the terms or the privacy policy change in substance; everyone agrees again.
    public static let currentVersion = 1
    private static let versionKey = "legal.acceptedVersion"
    private static let dateKey = "legal.acceptedAt"

    public static var isAccepted: Bool {
        UserDefaults.standard.integer(forKey: versionKey) >= currentVersion
    }

    public static func accept() {
        UserDefaults.standard.set(currentVersion, forKey: versionKey)
        UserDefaults.standard.set(Date(), forKey: dateKey)
    }
}

/// Shows one legal document, scrollable and selectable.
public struct LegalDocumentView: View {
    private let document: LegalDocument
    private let showsTitle: Bool

    /// `showsTitle: false` when the surrounding view already shows the title.
    public init(_ document: LegalDocument, showsTitle: Bool = true) {
        self.document = document
        self.showsTitle = showsTitle
    }

    private var blocks: [LegalDocument.Block] {
        let all = LegalDocument.blocks(of: document.markdown)
        guard !showsTitle, case .heading(1, _)? = all.first else { return all }
        return Array(all.dropFirst())
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case let .heading(level, text):
                        Text(Self.inline(text))
                            .font(level == 1 ? .title.bold() : .headline)
                            .padding(.top, level == 1 ? 0 : 8)
                    case let .bullet(text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•")
                            Text(Self.inline(text))
                        }
                    case let .paragraph(text):
                        Text(Self.inline(text))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding()
        }
    }

    /// Inline styles only: full parsing would turn "1. Scope" into a list item and drop the number.
    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Asks once before first use: links to both documents and an Accept button.
public struct LegalConsentView: View {
    private let onAccept: () -> Void
    @State private var shown: LegalDocument?

    public init(onAccept: @escaping () -> Void) {
        self.onAccept = onAccept
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                Text("Before you start", bundle: KitLocalization.bundle, comment: "Heading of the first-launch consent.")
            } icon: {
                Image(systemName: "checkmark.shield")
            }
            .font(.title2.bold())
            Text("Only control Macs that belong to you or that you are allowed to control. Please read the Terms of Use and the Privacy Policy. By choosing Accept, you agree to them.",
                 bundle: KitLocalization.bundle, comment: "First-launch consent text.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(LegalDocument.allCases) { document in
                    Button {
                        shown = document
                    } label: {
                        Label(document.title, systemImage: "doc.text")
                    }
                }
            }
            HStack {
                Spacer()
                Button {
                    LegalConsent.accept()
                    onAccept()
                } label: {
                    Text("Accept", bundle: KitLocalization.bundle, comment: "Button: agree to the terms and the privacy policy.")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .sheet(item: $shown) { document in
            LegalDocumentSheet(document: document)
        }
    }
}

/// A document with a title bar and a Done button, for sheets on both platforms.
public struct LegalDocumentSheet: View {
    private let document: LegalDocument
    @Environment(\.dismiss) private var dismiss

    public init(document: LegalDocument) {
        self.document = document
    }

    public var body: some View {
        NavigationStack {
            LegalDocumentView(document, showsTitle: false)
                .navigationTitle(document.title)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Text("Done", bundle: KitLocalization.bundle, comment: "Button: close a legal document.")
                        }
                    }
                }
        }
        #if os(macOS)
        .frame(width: 560, height: 620)
        #endif
    }
}
