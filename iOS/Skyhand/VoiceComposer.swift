import AVFoundation
import RemoteProtocol
import Speech
import SwiftUI

/// Type or speak (Thai or English) on the phone, check it, then send it to the Mac in one go.
/// Better than typing letter by letter for Thai, long text and dictation.
struct VoiceComposer: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var speech = SpeechInput()
    @State private var text = ""
    @AppStorage("voiceLocale") private var localeID = "th-TH"
    /// "" = wherever the cursor is; else an agent session id: its terminal comes to the front first.
    @State private var target = ""
    @State private var sending = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    TextField("Type, or tap the mic and speak…", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused)
                        .fieldBackground()

                    HStack(spacing: Theme.Space.s) {
                        Picker("Language", selection: $localeID) {
                            Text("Thai").tag("th-TH")
                            Text("English").tag("en-US")
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        Spacer()
                        Button {
                            if speech.isRecording { speech.stop() } else {
                                focused = false
                                speech.start(locale: localeID, base: text, hints: VoiceVocabulary.hints(session)) { text = $0 }
                            }
                        } label: {
                            Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(speech.isRecording ? Theme.bad : Theme.accent)
                                .symbolEffect(.pulse, isActive: speech.isRecording && !reduceMotion)
                        }
                        .accessibilityLabel(speech.isRecording ? String(localized: "Stop listening") : String(localized: "Speak"))
                    }
                    if let error = speech.error {
                        ProblemCard(title: Text("Can't listen"), message: error) {
                            if speech.needsSettings {
                                Button("Open Settings") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                                .buttonStyle(.quiet)
                            }
                        }
                    }


                    HStack(spacing: Theme.Space.xs + 2) {
                        Button { send(enter: false) } label: {
                            Text("Send text").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.quiet)
                        Button { send(enter: true) } label: {
                            Label("Send + Enter", systemImage: "return").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.primary)
                    }
                    .controlSize(.large)
                    .disabled(text.isEmpty || sending)

                    Text(target.isEmpty ? String(localized: "Text is typed wherever the cursor is on the Mac.")
                                        : String(localized: "The agent's terminal comes to the front on the Mac, then the text goes in. Send + Enter gives the agent your instruction."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .themedList()
            .sheetChrome("Type or speak")
            .onAppear { focused = true }
            .onDisappear { speech.stop() }
        }
    }


    private func send(enter: Bool) {
        speech.stop()
        session.type(text)
        if enter { session.key(KeyMap.returnKey) }
        text = ""
        dismiss()
    }
}

/// On-device-preferred live speech recognition.
@MainActor
final class SpeechInput: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var error: String?
    /// The error is a permission the user has to turn on in Settings.
    @Published private(set) var needsSettings = false
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// `hints`: words to expect (names, project names, terms), see `VoiceVocabulary`.
    func start(locale: String, base: String, hints: [String] = [], onText: @escaping (String) -> Void) {
        error = nil
        needsSettings = false
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.error = String(localized: "Speech recognition isn’t allowed. Turn it on in Settings › Skyhand.")
                    self.needsSettings = true
                    return
                }
                AVAudioApplication.requestRecordPermission { ok in
                    Task { @MainActor in
                        guard ok else {
                            self.error = String(localized: "Microphone access isn’t allowed. Turn it on in Settings › Skyhand.")
                            self.needsSettings = true
                            return
                        }
                        self.begin(locale: locale, base: base, hints: hints, onText: onText)
                    }
                }
            }
        }
    }

    private func begin(locale: String, base: String, hints: [String], onText: @escaping (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)), recognizer.isAvailable else {
            error = String(localized: "Speech recognition isn’t available for this language right now.")
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            request.contextualStrings = hints
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            isRecording = true
            let prefix = base.isEmpty ? "" : base + " "
            task = recognizer.recognitionTask(with: request) { [weak self] result, err in
                Task { @MainActor in
                    if let result { onText(prefix + result.bestTranscription.formattedString) }
                    if err != nil || result?.isFinal == true { self?.stop() }
                }
            }
        } catch {
            self.error = String(localized: "Couldn’t start the microphone: \(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        guard isRecording || task != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        task = nil
        request = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
