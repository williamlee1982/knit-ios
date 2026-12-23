#if os(iOS)
    import KnitAppCore
    import SwiftUI
    import UIKit
    import Vision
    #if !targetEnvironment(macCatalyst)
        import VisionKit
    #else
        import AVFoundation
    #endif

    /// The sheet that scans another person's verify code and hands back the first one it reads (ADR 2026-10.65xx).
    internal struct CodeScannerSheet: View {
        @State private var model: CodeScannerModel
        @Environment(\.dismiss) private var dismiss
        @Environment(\.scenePhase) private var scenePhase
        private let scanned: (String) -> Void

        /// A scanner over `camera`, which hands the text it reads to `scanned`.
        init(camera: any CameraAccess, scanned: @escaping (String) -> Void) {
            _model = State(initialValue: CodeScannerModel(camera: camera))
            self.scanned = scanned
        }

        var body: some View {
            NavigationStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // A container of its own, so the sheet's identifier leaves the state's on the element inside.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AccessibilityID.scanScreen)
                    .navigationTitle(Copy.Profile.scan)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(Copy.Common.cancel) { dismiss() }
                        }
                    }
            }
            .task { await model.prepare() }
            // Back from the permission prompt or the Settings app: the answer may have changed.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await model.prepare() }
                }
            }
            // Opaque, as the other sheets are: text over the glass took its contrast from the screen behind.
            .presentationBackground(.background)
        }

        @ViewBuilder private var content: some View {
            let state = AccessibilityID.scanState(model.accessibilityState)
            switch model.phase {
            case .checking:
                ProgressView()
                    .accessibilityIdentifier(state)
            case .scanning:
                CodeScannerCamera(scanned: scanned) { model.failed() }
                    .ignoresSafeArea(edges: .bottom)
                    .safeAreaInset(edge: .bottom) {
                        Text(model.text ?? "")
                            .padding(Layout.large)
                            .frame(maxWidth: .infinity)
                            // Opaque: text over the camera would take its contrast from whatever it sees.
                            .background(.background)
                            .accessibilityIdentifier(state)
                    }
            case .denied, .unsupported, .unavailable:
                ScrollView {
                    VStack(spacing: Layout.large) {
                        Text(model.text ?? "")
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier(state)
                        if model.offersSettings {
                            OpenSettingsButton()
                        }
                    }
                    .padding(Layout.page)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    #if !targetEnvironment(macCatalyst)
    /// VisionKit's scanner, reading QR codes only, which hands back the first payload it reads and then stops, as
    /// Android's scanner latches its first decode (`QrScannerContent.kt`).
    private struct CodeScannerCamera: UIViewControllerRepresentable {
        let scanned: (String) -> Void
        let failed: () -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(scanned: scanned, failed: failed)
        }

        func makeUIViewController(context: Context) -> UIViewController {
            // A demo camera reaches here on the Simulator, which has no scanner: say so rather than build one.
            guard DataScannerViewController.isSupported else {
                context.coordinator.fail()
                return UIViewController()
            }
            let scanner = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.qr])],
                qualityLevel: .balanced,
                recognizesMultipleItems: false,
                isHighFrameRateTrackingEnabled: false,
                isGuidanceEnabled: true,
                isHighlightingEnabled: true
            )
            scanner.delegate = context.coordinator
            return scanner
        }

        func updateUIViewController(_ controller: UIViewController, context: Context) {
            if let scanner = controller as? DataScannerViewController {
                context.coordinator.start(scanner)
            }
        }

        static func dismantleUIViewController(_ controller: UIViewController, coordinator _: Coordinator) {
            (controller as? DataScannerViewController)?.stopScanning()
        }

        @MainActor
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            private let scanned: (String) -> Void
            private let failed: () -> Void
            private var started = false
            private var read = false

            init(scanned: @escaping (String) -> Void, failed: @escaping () -> Void) {
                self.scanned = scanned
                self.failed = failed
            }

            /// Starts the camera once, after the update that asked for it: a failure changes the sheet, which an
            /// update must not do mid-pass.
            func start(_ scanner: DataScannerViewController) {
                guard !started else {
                    return
                }
                started = true
                Task {
                    do {
                        try scanner.startScanning()
                    } catch {
                        failed()
                    }
                }
            }

            /// Reports a failure once the current update has finished.
            func fail() {
                Task { failed() }
            }

            func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems _: [RecognizedItem]) {
                guard !read else {
                    return
                }
                for case .barcode(let barcode) in addedItems {
                    guard let text = barcode.payloadStringValue else {
                        continue
                    }
                    read = true
                    dataScanner.stopScanning()
                    scanned(text)
                    return
                }
            }

            func dataScanner(
                _: DataScannerViewController,
                becameUnavailableWithError _: DataScannerViewController.ScanningUnavailable
            ) {
                failed()
            }
        }
    }
    #else

    /// Mac Catalyst has no VisionKit scanner: the same sheet over AVFoundation's metadata output,
    /// reading QR codes only and latching the first payload, as the VisionKit one does.
    private struct CodeScannerCamera: UIViewControllerRepresentable {
        let scanned: (String) -> Void
        let failed: () -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(scanned: scanned, failed: failed)
        }

        func makeUIViewController(context: Context) -> UIViewController {
            context.coordinator.makeViewController()
        }

        func updateUIViewController(_: UIViewController, context: Context) {
            context.coordinator.start()
        }

        static func dismantleUIViewController(_: UIViewController, coordinator: Coordinator) {
            coordinator.stop()
        }

        @MainActor
        final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
            private let scanned: (String) -> Void
            private let failed: () -> Void
            private let session = AVCaptureSession()
            private let queue = DispatchQueue(label: "knit.codescanner")
            private var started = false
            private var read = false

            init(scanned: @escaping (String) -> Void, failed: @escaping () -> Void) {
                self.scanned = scanned
                self.failed = failed
            }

            func makeViewController() -> UIViewController {
                let controller = PreviewViewController()
                controller.previewLayer.session = session
                controller.previewLayer.videoGravity = .resizeAspectFill
                return controller
            }

            /// Configures and starts the session once, off the main queue; a Mac with no camera, or a
            /// session that will not configure, reports failure like an unsupported scanner does.
            func start() {
                guard !started else {
                    return
                }
                started = true
                queue.async { [session] in
                    guard let device = AVCaptureDevice.default(for: .video),
                        let input = try? AVCaptureDeviceInput(device: device),
                        session.canAddInput(input)
                    else {
                        Task { @MainActor in self.failed() }
                        return
                    }
                    let output = AVCaptureMetadataOutput()
                    session.beginConfiguration()
                    session.addInput(input)
                    guard session.canAddOutput(output) else {
                        session.commitConfiguration()
                        Task { @MainActor in self.failed() }
                        return
                    }
                    session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    output.metadataObjectTypes = [.qr]
                    session.commitConfiguration()
                    session.startRunning()
                }
            }

            func stop() {
                queue.async { [session] in
                    if session.isRunning {
                        session.stopRunning()
                    }
                }
            }

            nonisolated func metadataOutput(
                _: AVCaptureMetadataOutput,
                didOutput metadataObjects: [AVMetadataObject],
                from _: AVCaptureConnection
            ) {
                // The delegate queue is the main queue, set where the output is configured. Read the
                // payloads out first: the metadata objects themselves must not cross isolation.
                let payloads = metadataObjects.compactMap { object -> String? in
                    guard let code = object as? AVMetadataMachineReadableCodeObject, code.type == .qr else {
                        return nil
                    }
                    return code.stringValue
                }
                MainActor.assumeIsolated {
                    guard !read, let text = payloads.first else {
                        return
                    }
                    read = true
                    stop()
                    scanned(text)
                }
            }
        }

        /// A view controller whose view is the camera preview.
        private final class PreviewViewController: UIViewController {
            let previewLayer = AVCaptureVideoPreviewLayer()

            override func viewDidLoad() {
                super.viewDidLoad()
                view.layer.addSublayer(previewLayer)
            }

            override func viewDidLayoutSubviews() {
                super.viewDidLayoutSubviews()
                previewLayer.frame = view.bounds
            }
        }
    }
    #endif
#endif
