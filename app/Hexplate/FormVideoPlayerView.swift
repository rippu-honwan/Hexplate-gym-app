import AVKit
import HexplateCore
import SwiftUI

/// Metadata shown in the corner HUD during Form Video playback (F9).
struct FormVideoHUD: Equatable, Sendable {
    let exerciseName: String
    let setLabel: String
    let rir: Double?
    let rpe: Double?
    let velocityLoss: Double?
    let repSpeeds: [Double]
    let date: String?

    init(
        exerciseName: String,
        setLabel: String,
        rir: Double?,
        rpe: Double?,
        velocityLoss: Double?,
        repSpeeds: [Double] = [],
        date: String?
    ) {
        self.exerciseName = exerciseName
        self.setLabel = setLabel
        self.rir = rir
        self.rpe = rpe
        self.velocityLoss = velocityLoss
        self.repSpeeds = repSpeeds
        self.date = date
    }
}

/// Full-screen form video player with static set-stats HUD and graceful missing-file handling.
struct FormVideoPlayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let ref: FormVideoRef
    let hud: FormVideoHUD
    let onDelete: (() -> Void)?

    @State private var player: AVPlayer?
    @State private var isMuted = true
    @State private var confirmDelete = false

    var body: some View {
        let localURL = FormVideoStore.videoURL(for: ref)
        NavigationStack {
            ZStack(alignment: .bottomLeading) {
                Color.black.ignoresSafeArea()

                if localURL != nil, let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea()
                    hudOverlay
                        .padding(.horizontal, 16)
                        .padding(.bottom, 56)
                } else {
                    ContentUnavailableView {
                        Label("Video not on this device", systemImage: "video.slash")
                            .foregroundStyle(.white)
                    } description: {
                        Text("Form videos stay on the phone where they were recorded.")
                            .foregroundStyle(.white.opacity(0.75))
                    } actions: {
                        if onDelete != nil {
                            Button("Remove video link", role: .destructive) {
                                confirmDelete = true
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(hud.exerciseName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if localURL != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            isMuted.toggle()
                            player?.isMuted = isMuted
                        } label: {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .accessibilityLabel(isMuted ? "Unmute" : "Mute")
                    }
                }
                if onDelete != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Remove form video", systemImage: "trash", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .onAppear {
                guard let url = localURL else { return }
                let avPlayer = AVPlayer(url: url)
                avPlayer.isMuted = isMuted
                player = avPlayer
                avPlayer.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
            .confirmationDialog("Remove form video?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    FormVideoStore.delete(ref)
                    onDelete?()
                    dismiss()
                }
            } message: {
                Text("The video file will be deleted from this phone.")
            }
        }
    }

    private var hudOverlay: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hud.exerciseName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(verbatim: hud.setLabel)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
            HStack(spacing: 8) {
                if let rir = hud.rir {
                    Text(verbatim: "RIR \(Format.number(rir, decimals: 1))")
                } else if let rpe = hud.rpe {
                    Text(verbatim: "RPE \(Format.number(rpe, decimals: 1))")
                }
                if let loss = hud.velocityLoss {
                    let pct = Int((loss * 100).rounded())
                    Text(verbatim: "−\(pct)% vel")
                        .accessibilityLabel(tr("Relative velocity loss {0}%", pct))
                }
                if let date = hud.date {
                    Text(verbatim: date)
                }
            }
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.8))

            if hud.repSpeeds.count >= 4 {
                let tailAlert = (hud.velocityLoss ?? 0) >= 0.20
                let count = hud.repSpeeds.count
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(hud.repSpeeds.enumerated()), id: \.offset) { idx, speed in
                        let clamped = min(1.0, max(0.0, speed))
                        let isTailSlow = tailAlert && idx >= count - 2
                        Capsule()
                            .fill(isTailSlow ? Color.orange : Color.white.opacity(0.85))
                            .frame(width: 4, height: max(4, 22 * clamped))
                    }
                }
                .frame(height: 22, alignment: .bottom)
                .padding(.top, 2)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Per-rep relative velocity ({0} reps)", count))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false)
    }
}
