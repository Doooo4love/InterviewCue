import Foundation
import AppKit
import PDFKit

public enum ContextStoreError: LocalizedError {
    case unreadableFile(String)
    case directoryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return AppLocalization.t("无法读取文件: \(path)", "Unable to read file: \(path)")
        case .directoryNotFound(let path):
            return AppLocalization.t("文件夹不存在或无法访问: \(path)", "Folder does not exist or cannot be accessed: \(path)")
        }
    }
}

@MainActor
public final class ContextStore: ObservableObject {
    @Published public var settings: InterviewSettings
    @Published public var history: [QAExchange]

    public let storageDirectory: URL
    private let profileURL: URL
    private let historyURL: URL
    private let maxImportedDigestChars = 25_000
    private let maxHistoryItems = 200

    public init(storageDirectory: URL? = nil) {
        let resolvedDir: URL
        if let storageDirectory {
            resolvedDir = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            resolvedDir = appSupport.appendingPathComponent("InterviewCue", isDirectory: true)
        }

        self.storageDirectory = resolvedDir
        self.profileURL = resolvedDir.appendingPathComponent("profile.json")
        self.historyURL = resolvedDir.appendingPathComponent("history.json")
        self.settings = InterviewSettings()
        self.history = []

        load()
        AppLocalization.set(settings.uiLanguage)
    }

    public func save() {
        AppLocalization.set(settings.uiLanguage)
        ensureDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        if let profileData = try? encoder.encode(settings) {
            try? profileData.write(to: profileURL, options: [.atomic])
        }
        if let historyData = try? encoder.encode(history) {
            try? historyData.write(to: historyURL, options: [.atomic])
        }
    }

    @discardableResult
    public func importDocument(from url: URL) throws -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let extracted = try Self.extractText(from: url)
        let trimmed = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ContextStoreError.unreadableFile(url.lastPathComponent)
        }

        let header = "=== 文件: \(url.lastPathComponent) ==="
        let entry = "\(header)\n\(trimmed)"
        if settings.importedFilesSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings.importedFilesSummary = Self.capDigest(entry, maxChars: maxImportedDigestChars)
        } else {
            let combined = settings.importedFilesSummary + "\n\n" + entry
            settings.importedFilesSummary = Self.capDigest(combined, maxChars: maxImportedDigestChars)
        }
        save()
        return entry
    }

    @discardableResult
    public func scanBackgroundDirectory(_ url: URL) throws -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ContextStoreError.directoryNotFound(url.path)
        }

        settings.backgroundDirectoryPath = url.path

        let supportedExtensions: Set<String> = ["md", "txt", "pdf", "json"]
        let skippedDirs: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "Pods", ".venv", "venv"]

        var collectedFiles: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isHiddenKey, .nameKey]

        if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                let resourceValues = try? fileURL.resourceValues(forKeys: Set(keys))
                let name = resourceValues?.name ?? fileURL.lastPathComponent
                let isHidden = (resourceValues?.isHidden == true) || name.hasPrefix(".")

                if resourceValues?.isDirectory == true {
                    if isHidden || skippedDirs.contains(name) {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                if isHidden {
                    continue
                }

                let ext = fileURL.pathExtension.lowercased()
                if supportedExtensions.contains(ext) {
                    collectedFiles.append(fileURL)
                }
            }
        }

        collectedFiles.sort { $0.path < $1.path }

        var digestParts: [String] = []
        var totalChars = 0
        let rootPath = url.standardizedFileURL.path

        for fileURL in collectedFiles {
            guard totalChars < maxImportedDigestChars else { break }
            guard let content = try? Self.extractText(from: fileURL) else { continue }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let relativePath: String
            let filePath = fileURL.standardizedFileURL.path
            if filePath.hasPrefix(rootPath + "/") {
                relativePath = String(filePath.dropFirst(rootPath.count + 1))
            } else {
                relativePath = fileURL.lastPathComponent
            }

            let section = "=== \(relativePath) ===\n\(trimmed)"
            let remaining = maxImportedDigestChars - totalChars
            if section.count <= remaining {
                digestParts.append(section)
                totalChars += section.count + 2
            } else if remaining > 80 {
                let truncated = String(section.prefix(remaining - 24)) + "\n...[已截断]"
                digestParts.append(truncated)
                totalChars = maxImportedDigestChars
                break
            } else {
                break
            }
        }

        let digest = digestParts.joined(separator: "\n\n")
        settings.importedFilesSummary = Self.capDigest(digest, maxChars: maxImportedDigestChars)
        save()
        return settings.importedFilesSummary
    }

    public func clearImportedFiles() {
        settings.importedFilesSummary = ""
        settings.backgroundDirectoryPath = ""
        save()
    }

    public func appendExchange(_ exchange: QAExchange) {
        history.append(exchange)
        if history.count > maxHistoryItems {
            history.removeFirst(history.count - maxHistoryItems)
        }
        save()
    }

    public func clearHistory() {
        history.removeAll()
        save()
    }

    // MARK: - Private Helpers

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: profileURL),
           let loadedSettings = try? decoder.decode(InterviewSettings.self, from: data) {
            self.settings = loadedSettings
        }

        if let data = try? Data(contentsOf: historyURL),
           let loadedHistory = try? decoder.decode([QAExchange].self, from: data) {
            self.history = loadedHistory
        }
    }

    private static func extractText(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let document = PDFDocument(url: url) else {
                throw ContextStoreError.unreadableFile(url.lastPathComponent)
            }
            var pages: [String] = []
            for idx in 0..<document.pageCount {
                if let pageText = document.page(at: idx)?.string {
                    let trimmed = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        pages.append(trimmed)
                    }
                }
            }
            return pages.joined(separator: "\n\n")
        }

        if ext == "rtf" {
            let data = try Data(contentsOf: url)
            if let attributed = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ) {
                return attributed.string
            }
        }

        let data = try Data(contentsOf: url)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        throw ContextStoreError.unreadableFile(url.lastPathComponent)
    }

    private static func capDigest(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let suffix = "\n...[已达到 \(maxChars) 字符上限，后续内容省略]"
        let keepCount = max(0, maxChars - suffix.count)
        return String(text.prefix(keepCount)) + suffix
    }
}
