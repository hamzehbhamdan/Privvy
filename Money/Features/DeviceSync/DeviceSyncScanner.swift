#if os(iOS)
import AVFoundation
import MoneyCore
import SwiftUI
import VisionKit

/// Settings › Sync with Mac › Pair with Mac: reads the QR code Finances shows on the Mac and pairs with it. Asks for the
/// camera the first time. Debug builds also take the code pasted as text (the Mac's Debug "Copy pairing code"), for the
/// Simulator, which has no camera.
struct DeviceSyncScanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera = CameraAccess.checking
    @State private var cameraFailed = false
    @State private var pairing = false
    @State private var error: String?
    /// The last scan didn't go through: "Scan again" lets the camera read the same code again (it never does by itself,
    /// so a code the main cancelled isn't asked about over and over).
    @State private var failed = false
    @State private var attempt = 0
    #if DEBUG
    @State private var pasted = ""
    #endif

    /// Whether the camera can read codes here.
    enum CameraAccess {
        case checking, ready, denied, restricted, unsupported, unavailable
    }

    var body: some View {
        let sync = app.deviceSync
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(DeviceSyncWording.Keys.scannerInstruction)
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                    // Bound already (by iCloud or Nearby): a different Mac's code starts over.
                    if sync.isPaired || sync.peerName != nil {
                        WarningBox(text: "Pairing with a new Mac starts sync over. Your data stays.")
                    }
                    cameraView
                    if pairing {
                        HStack(spacing: 8) {
                            ProgressView()
                            // The main says Add? on its own screen (below); a device that isn't the main waits for it.
                            Text(sync.core.mayLead(sync.keyring) ? "Pairing\u{2026}" : DeviceSyncWording.Keys.waiting(for: sync.otherDevice))
                                .font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    }
                    if let error {
                        Text(error).font(Typography.sub).foregroundStyle(Theme.rust)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if failed && !pairing {
                        Button("Scan again") {
                            error = nil
                            failed = false
                            attempt += 1
                        }
                        .buttonStyle(.pill)
                    }
                    #if DEBUG
                    pasteField
                    #endif
                }
                .padding(20)
            }
            .background(Theme.fill)
            .navigationTitle("Pair with Mac")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .deviceSyncAddPrompt()
        .task { await checkCamera() }
        // Back from Settings with the camera allowed (or from anywhere): look again, unless it's already scanning.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, camera != .ready, camera != .checking else { return }
            Task { await checkCamera() }
        }
    }

    @ViewBuilder private var cameraView: some View {
        switch camera {
        case .checking:
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        case .ready:
            if cameraFailed {
                Text("The camera couldn't start. Close this and try again.")
                    .font(Typography.sub).foregroundStyle(Theme.rust)
            } else {
                QRScannerView(attempt: attempt, found: { if !failed { pair($0) } }, failed: { cameraFailed = true })
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 14))
                    .accessibilityLabel("Camera")
            }
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Text("Allow camera access in Settings to scan the code.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.pillGhost)
            }
        case .restricted:
            // Turned off by Screen Time or a profile: Settings › Finances can't change it.
            Text("Camera access is turned off on this \(Device.model).")
                .font(Typography.sub).foregroundStyle(Theme.muted)
        case .unsupported:
            Text("This \(Device.model) can't scan codes.")
                .font(Typography.sub).foregroundStyle(Theme.muted)
        case .unavailable:
            Text("The camera isn't available right now. Close this and try again.")
                .font(Typography.sub).foregroundStyle(Theme.muted)
        }
    }

    /// Asks for the camera the first time (until then the scanner reports itself unavailable), then looks again.
    private func checkCamera() async {
        guard DataScannerViewController.isSupported else { camera = .unsupported; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied: camera = .denied
        case .restricted: camera = .restricted
        case .authorized: camera = DataScannerViewController.isAvailable ? .ready : .unavailable
        default: camera = .unavailable
        }
    }

    #if DEBUG
    /// Debug only: the Mac's "Copy pairing code", pasted here.
    private var pasteField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Debug: paste pairing code").font(Typography.tiny).foregroundStyle(Theme.faint)
            TextField("Pairing code", text: $pasted, axis: .vertical)
                .font(.system(size: 13, design: .monospaced))
                .autocaps(.never)
                .autocorrectionDisabled()
                .lineLimit(1...4)
                .padding(10)
                .background(.white, in: .rect(cornerRadius: 10))
                .accessibilityIdentifier(DeviceSyncID.pasteField)
            HStack(spacing: 10) {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in pasted = text }
                }
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier(DeviceSyncID.pasteButton)
                Button("Pair") { pair(pasted) }
                    .buttonStyle(.pill)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pairing)
                    .accessibilityIdentifier(DeviceSyncID.pastePair)
            }
        }
    }
    #endif

    /// Joins the device showing the code (`scanned` trims it first). This iPhone, the main, asks "Add '<name>'?".
    private func pair(_ code: String) {
        guard !pairing else { return }
        pairing = true
        error = nil
        failed = false
        Task {
            defer { pairing = false }
            let sync = app.deviceSync
            let joinedBefore = sync.lastJoinedAt
            await sync.scanned(code)
            if sync.lastJoinedAt != joinedBefore {
                dismiss()
            } else {
                self.error = sync.joinProblem
                failed = true
            }
        }
    }
}

/// The camera, reading QR codes only. Reports each new code it sees once (again after `attempt` moves on), and starts
/// once it's on screen, saying so if it can't.
private struct QRScannerView: UIViewControllerRepresentable {
    let attempt: Int
    let found: (String) -> Void
    let failed: () -> Void

    func makeUIViewController(context: Context) -> ScannerHost {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, recognizesMultipleItems: false,
                                                isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        let host = ScannerHost(scanner: scanner)
        let coordinator = context.coordinator
        host.failed = { [weak coordinator] in coordinator?.failed() }
        return host
    }

    func updateUIViewController(_ host: ScannerHost, context: Context) {
        let coordinator = context.coordinator
        coordinator.found = found
        coordinator.failed = failed
        if coordinator.attempt != attempt {
            coordinator.attempt = attempt
            coordinator.last = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(attempt: attempt, found: found, failed: failed) }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var attempt: Int
        var found: (String) -> Void
        var failed: () -> Void
        var last: String?

        init(attempt: Int, found: @escaping (String) -> Void, failed: @escaping () -> Void) {
            self.attempt = attempt
            self.found = found
            self.failed = failed
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let code) = item, let text = code.payloadStringValue, text != last else { continue }
                last = text
                found(text)
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed()
        }
    }
}

/// Holds the scanner and starts it once it's in a window (starting it before can fail), and stops it on the way out.
private final class ScannerHost: UIViewController {
    let scanner: DataScannerViewController
    var failed: () -> Void = {}

    init(scanner: DataScannerViewController) {
        self.scanner = scanner
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(scanner)
        scanner.view.frame = view.bounds
        scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scanner.view)
        scanner.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !scanner.isScanning else { return }
        do { try scanner.startScanning() } catch { failed() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if scanner.isScanning { scanner.stopScanning() }
    }
}
#endif
