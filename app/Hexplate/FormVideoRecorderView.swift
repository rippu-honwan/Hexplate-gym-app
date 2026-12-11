import AVFoundation
import HexplateCore
import os
import PhotosUI
import SwiftUI
import UIKit

/// Dedicated non-MainActor controller owning a silent video-only `AVCaptureSession`.
/// Never configures audio input or alters the shared audio session so background music keeps playing
/// and microphone permission is never requested.
// ponytail: AVCaptureSession and AVCaptureMovieFileOutput are non-Sendable Objective-C classes;
// every configuration and lifecycle call is strictly confined to `captureQueue`, while the
// recording completion callback is guarded by `callbackLock`.
nonisolated final class FormVideoCaptureController: NSObject, @unchecked Sendable, AVCaptureFileOutputRecordingDelegate {
    private let captureQueue = DispatchQueue(label: "hexplate.formvideo.capture")
    private let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var currentPosition: AVCaptureDevice.Position = .back
    private var isConfigured = false
    private let callbackLock = OSAllocatedUnfairLock<(@MainActor @Sendable (URL?, String?) -> Void)?>(initialState: nil)

    var previewSession: AVCaptureSession { session }

    func configureAndStart(onError: @escaping @MainActor @Sendable (String) -> Void) {
        captureQueue.async { [self] in
            if !isConfigured {
                session.beginConfiguration()
                session.automaticallyConfiguresApplicationAudioSession = false
                if session.canSetSessionPreset(.high) {
                    session.sessionPreset = .high
                }
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: currentPosition),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else {
                    session.commitConfiguration()
                    Task { @MainActor in onError("Camera is unavailable on this device.") }
                    return
                }
                session.addInput(input)
                movieOutput.maxRecordedDuration = CMTime(
                    seconds: FormVideoStore.maxDurationSeconds,
                    preferredTimescale: 600
                )
                if session.canAddOutput(movieOutput) {
                    session.addOutput(movieOutput)
                }
                session.commitConfiguration()
                isConfigured = true
            }
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stopSession() {
        captureQueue.async { [self] in
            if movieOutput.isRecording {
                movieOutput.stopRecording()
            }
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func flipCamera() {
        captureQueue.async { [self] in
            guard isConfigured, !movieOutput.isRecording else { return }
            let next: AVCaptureDevice.Position = currentPosition == .back ? .front : .back
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: next),
                  let newInput = try? AVCaptureDeviceInput(device: device) else { return }
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            if session.canAddInput(newInput) {
                session.addInput(newInput)
                currentPosition = next
            }
            session.commitConfiguration()
        }
    }

    func startRecording(completion: @escaping @MainActor @Sendable (URL?, String?) -> Void) {
        captureQueue.async { [self] in
            guard isConfigured, session.isRunning, !movieOutput.isRecording else { return }
            callbackLock.withLock { $0 = completion }
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "hexplate-rec-\(UUID().uuidString).mov")
            movieOutput.startRecording(to: tempURL, recordingDelegate: self)
        }
    }

    func stopRecording() {
        captureQueue.async { [self] in
            guard movieOutput.isRecording else { return }
            movieOutput.stopRecording()
        }
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: (any Error)?
    ) {
        let cb = callbackLock.withLock { current in
            let saved = current
            current = nil
            return saved
        }
        let errMessage: String?
        if let error {
            // Reached maxRecordedDuration still produces a valid clip if finished successfully.
            let nsErr = error as NSError
            let successKey = nsErr.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
            errMessage = successKey == true ? nil : error.localizedDescription
        } else {
            errMessage = nil
        }
        let url: URL? = errMessage == nil ? outputFileURL : nil
        if url == nil {
            try? FileManager.default.removeItem(at: outputFileURL)
        }
        if let cb {
            Task { @MainActor in cb(url, errMessage) }
        }
    }
}

@MainActor
private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewHostView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }
}

/// Full-screen silent form video recorder with Photos library import fallback.
struct FormVideoRecorderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let exerciseName: String
    let onSaved: (FormVideoRef) -> Void

    @State private var controller = FormVideoCaptureController()
    @State private var cameraReady = false
    @State private var cameraUnavailableMessage: String?
    @State private var isRecording = false
    @State private var recordStart: Date?
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var pickedItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if cameraReady {
                    CameraPreviewView(session: controller.previewSession)
                        .ignoresSafeArea()
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "video.slash")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(cameraUnavailableMessage ?? String(localized: "Camera is unavailable on this device."))
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        PhotosPicker(selection: $pickedItem, matching: .videos) {
                            Label("Choose from library", systemImage: "photo.on.rectangle")
                                .font(.headline)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                VStack {
                    if isRecording, let start = recordStart {
                        TimelineView(.periodic(from: start, by: 0.5)) { ctx in
                            let elapsed = max(0, ctx.date.timeIntervalSince(start))
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 8, height: 8)
                                Text(verbatim: Format.seconds(elapsed))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                        }
                        .padding(.top, 12)
                    }

                    Spacer()

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.red.opacity(0.85), in: Capsule())
                            .padding(.bottom, 8)
                    }

                    if cameraReady && !isProcessing {
                        HStack(spacing: 32) {
                            PhotosPicker(selection: $pickedItem, matching: .videos) {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(.black.opacity(0.55), in: Circle())
                            }
                            .disabled(isRecording)
                            .accessibilityLabel("Choose from library")

                            Button {
                                toggleRecording()
                            } label: {
                                ZStack {
                                    Circle()
                                        .stroke(.white, lineWidth: 4)
                                        .frame(width: 72, height: 72)
                                    if isRecording {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(.red)
                                            .frame(width: 28, height: 28)
                                    } else {
                                        Circle()
                                            .fill(.red)
                                            .frame(width: 58, height: 58)
                                    }
                                }
                            }
                            .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")

                            Button {
                                controller.flipCamera()
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath.camera")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(.black.opacity(0.55), in: Circle())
                            }
                            .disabled(isRecording)
                            .accessibilityLabel("Switch camera")
                        }
                        .padding(.bottom, 28)
                    }
                }

                if isProcessing {
                    ZStack {
                        Color.black.opacity(0.65).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(.white)
                            Text("Saving form video…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                        }
                    }
                }
            }
            .navigationTitle(exerciseName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isProcessing)
                }
            }
            .task { await setupCamera() }
            .onDisappear { controller.stopSession() }
            .onChange(of: pickedItem) {
                guard let item = pickedItem else { return }
                pickedItem = nil
                Task { await handlePicked(item) }
            }
        }
    }

    private func setupCamera() async {
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil else {
            cameraUnavailableMessage = String(localized: "Camera is unavailable on this device. Choose a video from your library instead.")
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let granted: Bool
        switch status {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .video)
        default:
            granted = false
        }
        guard granted else {
            cameraUnavailableMessage = String(localized: "Camera access is off. Allow camera access in Settings or choose a video from your library.")
            return
        }
        cameraReady = true
        controller.configureAndStart { msg in
            cameraReady = false
            cameraUnavailableMessage = msg
        }
    }

    private func toggleRecording() {
        errorMessage = nil
        if isRecording {
            isRecording = false
            recordStart = nil
            controller.stopRecording()
        } else {
            isRecording = true
            recordStart = Date()
            controller.startRecording { url, err in
                isRecording = false
                recordStart = nil
                if let url {
                    Task { await processVideo(url: url) }
                } else if let err {
                    errorMessage = err
                }
            }
        }
    }

    private func handlePicked(_ item: PhotosPickerItem) async {
        isProcessing = true
        errorMessage = nil
        guard let picked = try? await item.loadTransferable(type: PickedFormVideo.self) else {
            isProcessing = false
            errorMessage = String(localized: "Could not load the selected video.")
            return
        }
        await processVideo(url: picked.tempURL)
    }

    private func processVideo(url: URL) async {
        isProcessing = true
        errorMessage = nil
        let ref = await FormVideoStore.importVideo(from: url, deleteSource: true)
        isProcessing = false
        if let ref {
            onSaved(ref)
            dismiss()
        } else {
            errorMessage = String(localized: "Video could not be saved (max 2 minutes and 50 MB).")
        }
    }
}
