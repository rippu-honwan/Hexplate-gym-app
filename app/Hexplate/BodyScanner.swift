import AVFoundation
import HexplateCore
import SwiftUI
import VisionKit

/// Full-screen live camera sheet that reads a Yamato DF870 or InBody 270S result QR code and returns the parsed scan.
struct BodyScannerSheet: View {
    let onResult: (BodyScanReading) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var rejectedOther = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Scan body scanner QR code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        .task {
            if access == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                access = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !DataScannerViewController.isSupported {
            ContentUnavailableView("Camera scanning unavailable", systemImage: "qrcode.viewfinder",
                                   description: Text("This device cannot scan QR codes with the camera."))
        } else if access == .denied || access == .restricted {
            ContentUnavailableView {
                Label("Camera access needed", systemImage: "camera")
            } description: {
                Text("Allow camera access in Settings to scan the body scanner QR code.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        } else if access == .authorized {
            BodyScannerView { text in
                if let result = BodyScanReading.parse(text) {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onResult(result)
                    dismiss()
                } else {
                    rejectedOther = true
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .bottom) {
                Text(rejectedOther ? "This QR code is not from a supported body scanner (DF870 or InBody 270S)." : "Point the camera at the QR code on the scanner screen.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 32)
            }
        } else {
            ProgressView()
        }
    }
}

/// `DataScannerViewController` wrapper limited to QR codes; reports every newly recognized payload.
private struct BodyScannerView: UIViewControllerRepresentable {
    let onPayload: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .accurate,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {
        context.coordinator.onPayload = onPayload
    }

    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        uiViewController.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onPayload: (String) -> Void
        private var lastPayload: String?

        init(onPayload: @escaping (String) -> Void) {
            self.onPayload = onPayload
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let code) = item, let text = code.payloadStringValue, text != lastPayload else { continue }
                lastPayload = text
                onPayload(text)
            }
        }
    }
}
