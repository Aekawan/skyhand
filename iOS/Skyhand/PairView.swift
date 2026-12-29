import AVFoundation
import RemoteProtocol
import SwiftUI
import VisionKit

/// Scan the QR code from the Mac's menu bar, or paste its link (Universal Clipboard works).
/// Every way this can go wrong has its own plain explanation and a next step: camera off,
/// no camera, a link that isn't Skyhand's.
struct PairView: View {
    /// The saved Mac to pair again, when that is what the sheet was opened for.
    var again: String?
    /// No Mac yet: the setup steps are open instead of folded away.
    var first = false
    /// Macs on this Apple Account that aren't in the list (removed earlier, or beyond Free's first Mac).
    var offers: [ICloudMacRecord] = []
    var onAdd: (ICloudMacRecord) -> Void = { _ in }
    let onInvite: (PairingInvite) -> Void
    @State private var link = ""
    @State private var error: String?
    @State private var camera: CameraState = .checking

    private enum CameraState { case checking, ready, denied, unsupported }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.l) {
                    if let again {
                        Text("Pair \(again) again. It stays in your list, and is only replaced once the new pairing works.")
                            .font(Theme.TextStyle.detail)
                            .foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !offers.isEmpty { accountMacs }

                    scanner
                        .frame(maxWidth: 380)

                    Text("On your Mac, click the Skyhand icon in the menu bar, then choose “Pair a new device”. Each code works once, within 10 minutes.")
                        .font(Theme.TextStyle.detail)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if let error {
                        ProblemCard(title: Text("That didn't work"), message: error) { EmptyView() }
                    }

                    pasteArea

                    if first {
                        ThemedSection("Set up in three steps",
                                      footer: ICloudPairing.forThisApp == nil ? nil : "A Mac signed in to your Apple Account shows up on the home screen by itself, about a minute after Skyhand starts on it.",
                                      padding: Theme.Space.m + 2) { SetupSteps() }
                    } else {
                        DisclosureGroup {
                            SetupSteps().padding(.top, Theme.Space.s)
                        } label: {
                            Text("Mac not set up yet?").font(Theme.TextStyle.rowTitle)
                        }
                        .tint(Theme.secondaryText)
                        .card()
                    }
                }
                .padding(.horizontal, Theme.Space.page)
                .padding(.vertical, Theme.Space.s)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .sheetChrome("Pair a Mac")
        }
        .task { await checkCamera() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await checkCamera() }
        }
    }

    /// No code needed for these: they are signed in to the same Apple Account.
    private var accountMacs: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("On your Apple Account").sectionCaption()
                .accessibilityAddTraits(.isHeader)
            ForEach(offers, id: \.id) { record in
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "icloud").foregroundStyle(Theme.secondaryText).accessibilityHidden(true)
                    Text(record.name).font(Theme.TextStyle.rowTitle)
                    Spacer()
                    Button("Add") { onAdd(record) }
                        .buttonStyle(.quiet)
                        .accessibilityLabel(String(localized: "Add \(record.name)"))
                }
            }
            Text("Adding asks for Face ID here, then for Allow on the Mac’s screen. For a Mac on another Apple Account, scan its code below.")
                .font(Theme.TextStyle.detail)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var scanner: some View {
        switch camera {
        case .checking:
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .fill(Theme.surface)
                .aspectRatio(1, contentMode: .fit)
                .overlay { ProgressView() }
                .accessibilityLabel("Starting the camera")
        case .ready:
            QRScanner { text in
                if let invite = PairingInvite(string: text) { onInvite(invite) }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.2)))
            .overlay(alignment: .bottom) {
                Text("Point the camera at the code on your Mac")
                    .chromePill()
                    .padding(.bottom, Theme.Space.s)
                    .accessibilityHidden(true)
            }
            .accessibilityElement()
            .accessibilityLabel("Camera viewfinder")
            .accessibilityHint("Point the camera at the pairing code on your Mac. Skyhand pairs as soon as it sees the code.")
        case .denied:
            ContentUnavailableView {
                Label("Camera access is off", systemImage: "camera")
            } description: {
                Text("Turn on Camera for Skyhand in Settings to scan the code. Or copy the link on your Mac and paste it below.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.primary)
            }
            .card()
        case .unsupported:
            ContentUnavailableView("This device can't scan codes", systemImage: "camera",
                                   description: Text("On your Mac, click “Copy link” in the pairing window, then paste it below."))
                .card()
        }
    }

    /// The fallback path. It becomes the screen's main action when the camera can't be used.
    private var pasteArea: some View {
        VStack(spacing: Theme.Space.s) {
            if camera == .ready || camera == .checking {
                pasteButton.buttonStyle(.quiet)
            } else {
                pasteButton.buttonStyle(.primary)
            }
            TextField("Or type the link: skyhand://pair?…", text: $link)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .font(.footnote.monospaced())
                .fieldBackground()
                .onSubmit { submit(link) }
                .accessibilityLabel("Pairing link")
        }
    }

    private var pasteButton: some View {
        Button {
            use(PairingClipboard.read())
        } label: {
            Label("Paste link from Mac", systemImage: "doc.on.clipboard")
                .frame(maxWidth: .infinity)
        }
    }

    private func submit(_ text: String) {
        use(PairingClipboard.parse(text))
    }

    private func use(_ link: Result<PairingInvite, PairingClipboard.Problem>) {
        switch link {
        case .success(let invite): error = nil; onInvite(invite)
        case .failure(let why): error = why.text
        }
    }

    private func checkCamera() async {
        guard DataScannerViewController.isSupported else { camera = .unsupported; return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            camera = DataScannerViewController.isAvailable ? .ready : .unsupported
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            camera = granted ? .ready : .denied
        default:
            camera = .denied
        }
    }
}

/// The pairing link copied on the Mac (Universal Clipboard), or what to do when it isn't one.
enum PairingClipboard {
    struct Problem: Error { let text: String }

    static func read() -> Result<PairingInvite, Problem> {
        guard let s = UIPasteboard.general.string else {
            return .failure(Problem(text: String(localized: "The clipboard is empty. On your Mac, click “Copy link” in the pairing window, then try again.")))
        }
        return parse(s)
    }

    static func parse(_ text: String) -> Result<PairingInvite, Problem> {
        guard let invite = PairingInvite(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .failure(Problem(text: String(localized: "That's not a Skyhand pairing link. Open a new pairing code on your Mac and copy its link again.")))
        }
        return .success(invite)
    }
}

/// VisionKit's live QR scanner; reports the first Skyhand link it sees.
private struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let text = code.payloadStringValue, PairingInvite(string: text) != nil else { continue }
                done = true
                scanner.stopScanning()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onCode(text)
            }
        }
    }
}
