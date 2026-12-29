import RemoteProtocol
import SwiftUI

/// "Type here": click the field on the Mac, then write in a normal iPhone text box (Thai, English,
/// dictation, paste, autocorrect all work) and send it. The Mac pastes it into the focused field,
/// so Thai and long text arrive whole, and puts its own clipboard back afterwards.
struct TypeHereBar: View {
    @EnvironmentObject private var session: RemoteSession
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            HStack(alignment: .bottom, spacing: Theme.Space.xs) {
                TextField("Text to type on the Mac", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .fieldBackground()
                    .submitLabel(.return)
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.quiet)
                .accessibilityLabel("Close typing box")
            }
            HStack(spacing: Theme.Space.xs) {
                Button { send(enter: false) } label: { Text("Send").frame(maxWidth: .infinity) }
                    .buttonStyle(.quiet)
                Button { send(enter: true) } label: { Text("Send + Enter").frame(maxWidth: .infinity) }
                    .buttonStyle(.primary)
            }
            .disabled(text.isEmpty || sending)
            HStack(spacing: Theme.Space.xs) {
                Text("Click the field on the Mac first, then tap Send.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
                Button {
                    close()
                    session.showSend = true
                } label: {
                    Label("Password or code", systemImage: "key")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: Theme.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }
        }
        .padding(Theme.Space.s)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        .frame(maxWidth: 640)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .onAppear { focused = true }
    }

    private func send(enter: Bool) {
        guard !text.isEmpty else { return }
        sending = true
        session.insertText(text, enter: enter) { ok in
            sending = false
            if ok { text = "" }   // stays open for the next message
        }
    }

    private func close() {
        focused = false
        session.typeBoxOpen = false
    }
}
