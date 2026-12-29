import Foundation

/// One workspace retains one login snapshot for every step, including ACK and retries.
struct ProjectFilesContext: Sendable {
    let baseURL: URL
    let sessionID: String
    let language: String
}

struct RemoteProjectFile: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let size: Int64
    var uid: String? = nil
    var source: String? = nil
    var isFolder: Bool? = nil
    var deviceId: String? = nil
    var projectKey: String? = nil
    var rowID: String { uid ?? [source ?? "desktop", deviceId ?? "", projectKey ?? "", id].joined(separator: ":") }
    var supportsPreview: Bool {
        isFolder != true && ContractCapabilities.previewExtensions.contains((name as NSString).pathExtension.lowercased())
    }
    func matches(_ other: RemoteProjectFile) -> Bool {
        if let uid, let otherUID = other.uid { return uid == otherUID }
        return id == other.id
    }
}

struct ProjectFileListing: Sendable {
    let files: [RemoteProjectFile]
    let count: Int
    let totalCount: Int?
    let truncated: Bool

    init(files: [RemoteProjectFile], count: Int? = nil, totalCount: Int? = nil, truncated: Bool? = nil) {
        self.files = files
        self.count = count ?? files.count
        self.totalCount = totalCount
        // Old desktops and servers returned no metadata at their 2,000-file ceiling.
        self.truncated = truncated ?? (files.count >= 2000)
    }
}

struct ProjectFileQuote: Decodable, Sendable {
    let credits: Int
    let balanceCents: Int64?
    var resourceHash: String? = nil
    var quoteCents: Int64? = nil
    var cashCurrency: String? = nil
    var estimated: Bool? = nil
    var exactCents: Double? = nil

    /// 下载报价的金额：exactCents 与 credits 都是「分」，不是积分（dev-board#2824）。
    /// 口径与用例见 contract/schema/billing.schema.json「下载报价」；没有合法价钱 → nil。
    func amountText(currency: String) -> String? {
        let cents = exactCents ?? Double(credits)
        guard cents >= 0, cents <= 1e11 else { return nil }
        if cents > 0, cents < 1 {
            return tr("workspace.quoteBelow", ["amount": SettingsView.formatAmount(cents: 1, currency: currency)])
        }
        let tenths = Int64((cents * 10).rounded())
        if cents < 10, tenths % 10 != 0 {
            return "\(currency == "USD" ? "$" : "¥")0.0\(tenths)"
        }
        return SettingsView.formatAmount(cents: Int64(cents.rounded()), currency: currency)
    }

    var monetaryEstimate: String? {
        guard let cents = quoteCents, let currency = cashCurrency, ["CNY", "USD"].contains(currency), cents >= 0 else { return nil }
        return (Decimal(cents) / 100).formatted(.currency(code: currency))
    }
}

/// Confirmed server terminal state: a later transfer needs a new quote and explicit consent.
struct ProjectFileTerminalError: UserFacingError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Keep this value for retry. Creating it is local; download creates the charged PULL.
struct ProjectFilePull: Codable, Sendable {
    let project: RelayProject
    let file: RemoteProjectFile
    let requestID: UUID

    init(project: RelayProject, file: RemoteProjectFile, requestID: UUID = UUID()) {
        self.project = project
        self.file = file
        self.requestID = requestID
    }
    func matches(project: RelayProject, file: RemoteProjectFile) -> Bool {
        guard self.project.matches(project) else { return false }
        let originalCloud = self.project.isCloud || self.file.source == "cloud" || self.file.source == "backup"
        let requestedCloud = project.isCloud || file.source == "cloud" || file.source == "backup"
        guard originalCloud == requestedCloud else { return false }
        if self.file.uid != nil && file.uid != nil { return self.file.matches(file) }
        return self.project.legacyID == project.legacyID && self.file.id == file.id
    }
}

struct BackupConsent: Decodable, Sendable {
    let enabled: Bool
    let decided: Bool
    let subscriptionActive: Bool
    let consentVersion: String?
    var cloudAccess: CloudAccess? = nil
    var billing: CloudBilling? = nil
    var canWriteCloud: Bool { cloudAccess?.canWrite ?? subscriptionActive }
    var canReadCloud: Bool { enabled && (cloudAccess?.canRead ?? subscriptionActive) }
}

protocol ProjectFilesServing: Sendable {
    func backupConsent() async throws -> BackupConsent
    func setBackupConsent(enabled: Bool) async throws -> BackupConsent
    func defaultProject() async throws -> RelayProject
    /// Whether the account can add bytes to persistent cloud storage right now.
    /// The cloud scratch project (临时项目) has no desktop behind it, so every upload there
    /// needs this; without it captures stay on the phone. Any failure answers `unknown`.
    func persistentCloudWritable() async -> CloudWritable
    func projects() async throws -> [RelayProject]
    func files(in project: RelayProject) async throws -> ProjectFileListing
    func quote(for file: RemoteProjectFile, in project: RelayProject) async throws -> ProjectFileQuote
    /// Persists an account-isolated UUID before a charged request can be sent.
    func preparePull(project: RelayProject, file: RemoteProjectFile) async throws -> ProjectFilePull
    /// Call only after the user accepts the quote. Repeat the same pull to retry.
    func download(_ pull: ProjectFilePull) async throws -> URL
    /// Keeps a shared cached preview alive until this reader releases its handle.
    func preview(project: RelayProject, file: RemoteProjectFile) async throws -> ProjectFilePreview
    func cancel(_ pull: ProjectFilePull) async throws
    func removePreview(_ url: URL) async
    func close() async
}

final class ProjectFilePreview: Sendable {
    let url: URL
    private let release: @Sendable () -> Void
    init(url: URL, release: @escaping @Sendable () -> Void) { self.url = url; self.release = release }
    deinit { release() }
}

extension ProjectFilesServing {
    func persistentCloudWritable() async -> CloudWritable { await API.shared.persistentCloudWritable() }
    func defaultProject() async throws -> RelayProject {
        guard let project = try await projects().first(where: { $0.isDefault == true }) else {
            throw APIError(message: tr("files.error.response"))
        }
        return project
    }
    func preview(project: RelayProject, file: RemoteProjectFile) async throws -> ProjectFilePreview {
        let pull = try await preparePull(project: project, file: file)
        let url = try await download(pull)
        return ProjectFilePreview(url: url) { Task { await self.removePreview(url) } }
    }
}

/// Directory navigation uses metadata only; entering a folder never pulls bytes.
struct ProjectFileDirectory {
    struct Folder: Identifiable, Equatable {
        let path: String
        var id: String { path }
        var name: String { String(path.split(separator: "/").last ?? "") }
    }
    let files: [RemoteProjectFile]

    static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
            .filter { $0 != "." }.joined(separator: "/")
    }

    func folders(in directory: String) -> [Folder] {
        let prefix = directory.isEmpty ? "" : directory + "/"
        let paths = files.compactMap { file -> String? in
            let path = Self.normalized(file.path)
            guard path.hasPrefix(prefix) else { return nil }
            let remainder = path.dropFirst(prefix.count).split(separator: "/")
            guard remainder.count > 1 || (remainder.count == 1 && file.isFolder == true) else { return nil }
            return prefix + remainder[0]
        }
        return Set(paths).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(Folder.init)
    }

    func files(in directory: String, matching query: String) -> [RemoteProjectFile] {
        files.filter { file in
            guard file.isFolder != true else { return false }
            if !query.isEmpty {
                return file.name.localizedCaseInsensitiveContains(query) || file.path.localizedCaseInsensitiveContains(query)
            }
            let components = Self.normalized(file.path).split(separator: "/")
            return components.dropLast().joined(separator: "/") == directory
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
