import AVFoundation
import HexplateCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Swift 6 `Transferable` movie wrapper that copies the picked file into `temporaryDirectory`
/// inside the importing closure before the system deletes the ephemeral provider URL.
nonisolated struct PickedFormVideo: Transferable, Sendable {
    let tempURL: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appending(path: "hexplate-pick-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedFormVideo(tempURL: dest)
        }
    }
}

/// On-device storage for F9 Form Videos (`Application Support/Hexplate/form-videos/`).
/// Files are excluded from iCloud device backups (`isExcludedFromBackup = true`), encrypted with
/// `.completeFileProtection`, stripped of location/camera metadata during export, and capped at
/// 50 MB post-export.
nonisolated enum FormVideoStore {
    static let maxDurationSeconds: Double = 120
    static let maxExportBytes: Int64 = 50 * 1024 * 1024
    static let defaultSweepAge: TimeInterval = 24 * 3600

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Hexplate/form-videos", directoryHint: .isDirectory)
    }

    static func ensureFolder() throws -> URL {
        let dir = folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
        return dir
    }

    static func videoURL(for ref: FormVideoRef) -> URL? {
        guard FormVideos.isValidId(ref.id) else { return nil }
        let dir = folder
        for ext in ["mp4", "mov"] {
            let candidate = dir.appending(path: "\(ref.id).\(ext)")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func thumbnailURL(for ref: FormVideoRef) -> URL? {
        guard FormVideos.isValidId(ref.id) else { return nil }
        return folder.appending(path: ref.thumb)
    }

    static func thumbnail(for ref: FormVideoRef) -> UIImage? {
        guard let url = thumbnailURL(for: ref) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// Exports `sourceURL` to a metadata-stripped `.mp4` (<= 50 MB, <= 120 s), generates its JPEG
    /// thumbnail, atomically commits both to `form-videos/`, and returns the `FormVideoRef`.
    static func importVideo(from sourceURL: URL, deleteSource: Bool = true) async -> FormVideoRef? {
        defer {
            if deleteSource {
                try? FileManager.default.removeItem(at: sourceURL)
            }
        }

        let asset = AVURLAsset(url: sourceURL)
        guard let rawDuration = try? await asset.load(.duration) else { return nil }
        let durationSec = CMTimeGetSeconds(rawDuration)
        guard durationSec.isFinite,
              durationSec >= FormVideos.minDurationSec,
              durationSec <= maxDurationSeconds else { return nil }

        guard let dir = try? ensureFolder() else { return nil }
        let id = "vid_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        let tempOut = dir.appending(path: ".\(id).part.mp4")
        let finalOut = dir.appending(path: "\(id).mp4")
        let thumbOut = dir.appending(path: "\(id).jpg")
        try? FileManager.default.removeItem(at: tempOut)

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else {
            return nil
        }
        exporter.metadata = []
        exporter.metadataItemFilter = .forSharing()
        exporter.shouldOptimizeForNetworkUse = false

        do {
            try await exporter.export(to: tempOut, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: tempOut)
            return nil
        }

        // Enforce 50 MB cap strictly on the exported file before committing.
        let size = (try? FileManager.default.attributesOfItem(atPath: tempOut.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= maxExportBytes else {
            try? FileManager.default.removeItem(at: tempOut)
            return nil
        }

        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: tempOut.path)
            if FileManager.default.fileExists(atPath: finalOut.path) {
                try FileManager.default.removeItem(at: finalOut)
            }
            try FileManager.default.moveItem(at: tempOut, to: finalOut)
        } catch {
            try? FileManager.default.removeItem(at: tempOut)
            return nil
        }

        // Generate orientation-corrected JPEG thumbnail using modern async image(at:).
        let finalAsset = AVURLAsset(url: finalOut)
        let generator = AVAssetImageGenerator(asset: finalAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        if let result = try? await generator.image(at: .zero) {
            let uiImage = UIImage(cgImage: result.image)
            if let jpeg = uiImage.jpegData(compressionQuality: 0.8) {
                try? jpeg.write(to: thumbOut, options: .completeFileProtection)
            }
        }

        let roundedDur = (durationSec * 10).rounded() / 10
        return FormVideoRef(id: id, durationSec: roundedDur, thumb: "\(id).jpg")
    }

    static func delete(_ ref: FormVideoRef) {
        guard FormVideos.isValidId(ref.id) else { return }
        let dir = folder
        for name in ["\(ref.id).mp4", "\(ref.id).mov", ref.thumb] {
            try? FileManager.default.removeItem(at: dir.appending(path: name))
        }
    }

    /// Removes unreferenced files in `form-videos/` older than `maxUnreferencedAge` (default 24 h),
    /// protecting any in-flight recording. Must be invoked with a precomputed `referenced` set.
    static func sweep(referenced: Set<String>, maxUnreferencedAge: TimeInterval = defaultSweepAge) {
        let dir = folder
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-maxUnreferencedAge)
        for url in urls {
            let name = url.lastPathComponent
            let baseId: String
            if name.hasPrefix(".") && name.hasSuffix(".part.mp4") {
                baseId = String(name.dropFirst().dropLast(".part.mp4".count))
            } else {
                baseId = url.deletingPathExtension().lastPathComponent
            }
            if referenced.contains(baseId) { continue }
            let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if mod < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
