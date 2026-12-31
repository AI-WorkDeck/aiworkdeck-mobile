// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Copies of recordings under readable names, for the user to put somewhere in Files. The originals stay where they are.
struct RecordingExport: Identifiable {
    let id = UUID()
    let folder: URL
    let files: [(capture: UUID, url: URL)]

    /// Nil when there is nothing to export or no copy could be made; those captures then count as not saved.
    init?(_ items: [CaptureItem]) {
        let recordings = items.filter { $0.kind == .audio }
        guard !recordings.isEmpty else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        var files: [(capture: UUID, url: URL)] = []
        for item in recordings {
            let url = folder.appendingPathComponent(UploadQueue.fileName(for: item))
            if (try? FileManager.default.copyItem(at: item.localURL, to: url)) != nil { files.append((item.id, url)) }
        }
        guard !files.isEmpty else { try? FileManager.default.removeItem(at: folder); return nil }
        self.folder = folder
        self.files = files
    }

    /// The captures whose copies the user really stored: all of them, or the ones Files names.
    func captures(savedAt urls: [URL]) -> [UUID] {
        if urls.count == files.count { return files.map(\.capture) }
        let names = Set(urls.map(\.lastPathComponent))
        return files.filter { names.contains($0.url.lastPathComponent) }.map(\.capture)
    }
}

/// The system's "save to Files" sheet. It works on copies (`asCopy`): nothing is moved.
struct RecordingExportPicker: UIViewControllerRepresentable {
    let export: RecordingExport
    let onDone: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: export.files.map(\.url), asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDone: ([URL]) -> Void
        init(onDone: @escaping ([URL]) -> Void) { self.onDone = onDone }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onDone(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDone([]) }
    }
}
