import RemoteProtocol
import SwiftUI

/// Words the speech recognizer should expect when you dictate: your own list, plus names it could not
/// guess from the connected Mac (its agents, apps and project folders). They are handed to Apple's
/// recognizer as hints for one recognition at a time; the list itself is kept on this iPhone only.
@MainActor
enum VoiceVocabulary {
    /// The user's words, one per line.
    static let wordsKey = "voiceVocabulary"
    /// Whether names from the connected Mac are added (on unless turned off).
    static let fromMacKey = "voiceVocabularyFromMac"
    /// The recognizer is meant to get a short list: about a hundred phrases.
    static let limit = 100

    static func userWords(_ raw: String? = nil) -> [String] {
        let text = raw ?? UserDefaults.standard.string(forKey: wordsKey) ?? ""
        return clean(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    static var usesMac: Bool { UserDefaults.standard.object(forKey: fromMacKey) as? Bool ?? true }

    /// Names on the connected Mac that a recognizer tends to get wrong: agents first, then project
    /// folders, the apps that are open, and the apps used most.
    static func macWords(_ session: RemoteSession) -> [String] {
        var out: [String] = []
        out += session.runningApps.map(\.name)
        out += session.installedApps.sorted { ($0.useCount ?? 0) > ($1.useCount ?? 0) }.prefix(40).map(\.name)
        return clean(out)
    }

    /// What one recognition gets: the user's words first, so they are never the ones cut off.
    static func hints(_ session: RemoteSession?) -> [String] {
        var all = userWords()
        if usesMac, let session { all += macWords(session) }
        return Array(clean(all).prefix(limit))
    }

    private static func clean(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.compactMap { word in
            let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard w.count >= 2, w.count <= 60, w != "/", seen.insert(w.lowercased()).inserted else { return nil }
            return w
        }
    }
}

/// Settings › Voice typing words.
struct VoiceVocabularyView: View {
    @EnvironmentObject private var session: RemoteSession
    @AppStorage(VoiceVocabulary.wordsKey) private var words = ""
    @AppStorage(VoiceVocabulary.fromMacKey) private var fromMac = true
    @FocusState private var editing: Bool

    private var macWords: [String] { VoiceVocabulary.macWords(session) }
    private var used: Int { VoiceVocabulary.hints(session).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                ThemedSection("Your words",
                              footer: "One word or phrase per line, in Thai or English: names, project names, technical terms. Voice typing then expects them.") {
                    TextEditor(text: $words)
                        .focused($editing)
                        .frame(minHeight: 180)
                        .scrollContentBackground(.hidden)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body)
                        .accessibilityLabel("Your words")
                        .overlay(alignment: .topLeading) {
                            if words.isEmpty && !editing {
                                Text(verbatim: "Skyhand\nClaude Code\nweather-app\nพร้อมเพย์")
                                    .foregroundStyle(Theme.secondaryText.opacity(0.6))
                                    .padding(.top, 8).padding(.leading, 5)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }

                ThemedSection(footer: "Agents, project folders and apps of the Mac you're connected to are added by themselves, so you don't have to type them.") {
                    Toggle("Add names from my Mac", isOn: $fromMac)
                        .tint(Theme.ok)
                    if fromMac {
                        Divider().overlay(Theme.hairline).padding(.vertical, Theme.Space.s)
                        if macWords.isEmpty {
                            Text("Connect to a Mac to see its names here.")
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        } else {
                            Text(verbatim: macWords.prefix(40).joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Text("\(used) of \(VoiceVocabulary.limit) in use. The list stays on this iPhone and is only given to speech recognition as hints.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, Theme.Space.xxs)
            }
            .padding(Theme.Space.m)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Voice typing words")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
    }
}
