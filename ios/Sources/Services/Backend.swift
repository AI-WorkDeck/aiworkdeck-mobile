import Foundation
import os
import Security

/// 账号区域（dev-board#837）。大陆站与国际站是**两套账号体系**，同一个人在两边是两个号，
/// 所以区域跟着账号走，不跟着设备语言或系统地区走——只能由用户在登录页自己选。
///
/// 区域只在未登录的登录页切换；登录后固定，换区 = 退出登录后在登录页重选。
/// 存 UserDefaults 就够：它是偏好，不是凭据。
enum AccountRegion: String, CaseIterable, Sendable {
    /// 大陆站：手机号验证码（阿里云大陆短信）+ 邮箱验证码，已开通计费。
    case cn
    /// 国际站：没有短信通道（Twilio 未开、阿里云国际短信未开通），只走邮箱验证码；
    /// 计费尚未开通（dev-board#664）。
    case intl

    static let defaultsKey = "accountRegion"

    /// 缺省区域。**存量已登录用户没有这个键，必须落到大陆站**——他们的会话是大陆站发的，
    /// 缺省成别的区域等于升级后所有老用户的请求打到一个不认这个会话的主机上。
    static let fallback = AccountRegion(rawValue: ContractBrand.defaultSite)!

    /// The regions this brand offers. The sign-in page shows a choice only when there are two.
    static let offered = allCases.filter { ContractBrand.sites[$0.rawValue] != nil }

    /// Only offered regions are ever chosen or loaded (see `resolve`).
    var site: ContractBrand.Site { ContractBrand.sites[rawValue] ?? ContractBrand.sites[ContractBrand.defaultSite]! }

    var baseURL: URL { URL(string: site.backend)! }

    /// 界面显示名的契约键。
    var labelKey: String { "login.region.\(rawValue)" }

    /// 手机号验证码登录只在大陆站可用；国际站那边 `sms-login/send-code` 会因为网关未启用而失败。
    var allowsPhoneLogin: Bool { self == .cn }

    /// Privacy policy and user agreement for this region's site (same pages as Android `mobilePrivacyUrl` / `mobileTermsUrl`).
    var privacyURL: URL {
        switch self {
        case .cn:   URL(string: site.web + "/zh/legal/mobile-privacy?site=cn")!
        case .intl: URL(string: site.shortWeb + "/mobile-account/en/privacy?site=intl")!
        }
    }
    var termsURL: URL {
        switch self {
        case .cn:   URL(string: site.web + "/zh/legal/terms?site=cn")!
        case .intl: URL(string: site.shortWeb + "/mobile-account/en/terms?site=intl")!
        }
    }

    /// 站点收哪种钱。报价响应不带币种，由站点定（dev-board#2824）。
    var currency: String { self == .intl ? "USD" : "CNY" }

    /// 余额与充值入口。国际站计费未开通（dev-board#664），那边的余额行与入口整个不渲染；品牌在 App Store 什么都不卖时也不渲染。
    var billingEnabled: Bool { sellsPlan || sellsTopUp }
    var sellsPlan: Bool { self == .cn && ContractBrand.sellsPlan }
    var sellsTopUp: Bool { self == .cn && ContractBrand.sellsTopUp }
    /// The pay-later row. Outside the mainland it is read-only, for an app that sells and a site that sells top-ups.
    var showsPostpaid: Bool { self == .cn ? sellsTopUp : site.topUp && (ContractBrand.sellsPlan || ContractBrand.sellsTopUp) }

    /// 存的值读不懂（空、旧版本写的、被手改过）一律按缺省处理，不崩、不猜。
    static func resolve(_ stored: String?) -> AccountRegion {
        stored.flatMap(AccountRegion.init(rawValue:)).flatMap { offered.contains($0) ? $0 : nil } ?? fallback
    }

    static func load(from defaults: UserDefaults) -> AccountRegion {
        resolve(defaults.string(forKey: defaultsKey))
    }

    static func save(_ region: AccountRegion, to defaults: UserDefaults) {
        defaults.set(region.rawValue, forKey: defaultsKey)
        if defaults == .standard {
            L10n.apply(region: region)
        }
    }

    static var current: AccountRegion {
        get { load(from: .standard) }
        set { save(newValue, to: .standard) }
    }
}

extension AccountRegion {
    /// 请求头 `X-App-Language`：区域默认语言代码（大陆版 zh-CN，海外版 en-US）。
    var appLanguage: String { self == .intl ? "en-US" : "zh-CN" }
}

/// 语言默认跟账号区域走（大陆版 zh-Hans，海外版 en），当用户主动选了语言偏好时以偏好为准。
extension L10n {
    static func locale(for region: AccountRegion) -> String {
        region == .intl ? "en" : "zh-Hans"
    }

    /// 启动时或登录页切区域时调用：偏好为 system 时跟随手机语言，手机语言不支持时才用区域默认语言（X48）。
    static func apply(region: AccountRegion, defaults: UserDefaults = .standard) {
        if state.site != region.rawValue { state.site = region.rawValue }
        let pref = loadPreference(from: defaults)
        if preference != pref { preference = pref }
        let target = pref == systemPreference ? resolveSystemLocale(fallback: locale(for: region)) : normalize(pref, fallback: locale(for: region))
        if locale != target { locale = target }
    }

    static func selectLanguage(_ pref: String, region: AccountRegion = .current, defaults: UserDefaults = .standard) {
        setPreference(pref, regionFallback: locale(for: region), defaults: defaults)
    }
}

/// 后端地址。整个 App 只在这里指向服务器——
/// 所以绝不能写死在调用点上。
enum Backend {
    /// 当前账号区域的主机。**每次请求现读**，不缓存：登录页切区域后下一次请求就该打到新主机上。
    static var baseURL: URL { AccountRegion.current.baseURL }
}

// MARK: - 会话存储

let sessionLog = Logger(subsystem: ContractBrand.logSubsystem, category: "session")

/// 写 Keychain 失败。登录接口已经成功，但本机存不住会话——不能当登录成功，
/// 否则用户进了主界面，下一个请求就是「请先登录」（QA 2026-11-13 B3）。
struct SessionSaveError: UserFacingError {
    let status: OSStatus
    var errorDescription: String? { tr("error.sessionSaveFailed") }
}

/// 会话令牌存 Keychain，不存 UserDefaults——那是凭据，不是偏好。
/// UserDefaults 明文躺在沙盒里，设备被解锁取证时一览无余。
enum SessionStore {
    private static let service = ContractBrand.keychainService
    private static let account = "sessionId"

    /// 测试注入点：模拟 Keychain 写失败。
    nonisolated(unsafe) static var addItem: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    /// Injection points for the check of the queries themselves (scripts/check-identity.py ios-session, SessionStoreTests):
    /// under another service or account name an update no longer finds the saved session and signs the user out.
    nonisolated(unsafe) static var copyItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>) -> OSStatus = { SecItemCopyMatching($0, $1) }
    nonisolated(unsafe) static var deleteItem: (CFDictionary) -> OSStatus = { SecItemDelete($0) }

    static var current: String? {
#if DEBUG
        if SubscriptionUITestSeed.isOn { return "synthetic-subscription-test" }
#endif
        return read()
    }

    /// 存会话；失败就抛，调用方（登录）必须把它当登录失败。
    static func save(_ value: String) throws {
#if DEBUG
        if SubscriptionUITestSeed.isOn { return }
#endif
        clear()
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            // 只在本机解锁后可读，且不同步到 iCloud 钥匙串——
            // 尽调设备的会话不该跟着 Apple ID 漂到别的设备上。
            // 不用 WhenUnlocked：锁屏后的后台续传（录音、上传自愈）还要带会话。
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = addItem(q as CFDictionary)
        guard status != errSecSuccess else { AccountCarry.setSession(value); return }
#if DEBUG && targetEnvironment(simulator)
        // 仓库默认的 Debug 模拟器构建不签名（project.yml），没有 application-identifier
        // 授权，Keychain 一律回 errSecMissingEntitlement（-34018）。只为这种构建把会话
        // 退存到 UserDefaults，CI/QA 才能登录；Release 与真机构建不编进这条。
        if status == errSecMissingEntitlement {
            sessionLog.notice("Keychain unavailable in unsigned simulator build; using DEBUG-only fallback")
            UserDefaults.standard.set(value, forKey: debugFallbackKey)
            return
        }
#endif
        sessionLog.error("Keychain session write failed: OSStatus \(status, privacy: .public)")
        throw SessionSaveError(status: status)
    }

    static func clear() {
#if DEBUG
        if SubscriptionUITestSeed.isOn { return }
#endif
#if DEBUG && targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: debugFallbackKey)
#endif
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        _ = deleteItem(q as CFDictionary)
        AccountCarry.setSession(nil)
    }

#if DEBUG && targetEnvironment(simulator)
    private static let debugFallbackKey = "debug.simulatorSessionFallback"
#endif

    private static func read() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard copyItem(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else {
#if DEBUG && targetEnvironment(simulator)
            return UserDefaults.standard.string(forKey: debugFallbackKey)
#else
            return nil
#endif
        }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - 客户端

/// App-defined errors whose `errorDescription` is already text for the user (a `tr()` string or the
/// server's message). `userFacingMessage(for:)` shows these as they are; anything else (system,
/// Foundation, decoding) is mapped to a dictionary message so raw system text never reaches the UI (X24).
protocol UserFacingError: LocalizedError {}

struct APIError: UserFacingError {
    let message: String
    /// The server's machine-readable reason (`Envelope.kind`), when it gave one.
    var kind: String? = nil
    var errorDescription: String? { message }
}

private let networkLog = Logger(subsystem: ContractBrand.logSubsystem, category: "network")

/// 队列行等处给用户看的失败原因。系统网络错误的原文（如「TLS 错误导致安全连接失败。」）
/// 用户没法据此行动，换成词典里的说法；原文与错误码留在日志里供排查。
func userFacingMessage(for error: Error, fallback: String = tr("error.network")) -> String {
    if let known = error as? UserFacingError, let text = known.errorDescription, !text.isEmpty { return text }
    if let url = error as? URLError {
        networkLog.error("Request failed: URLError \(url.code.rawValue, privacy: .public) \(url.localizedDescription, privacy: .public)")
        switch url.code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
             .badServerResponse, .appTransportSecurityRequiresSecureConnection:
            return tr("error.unreachable")
        default:
            return tr("error.network")
        }
    }
    if error is DecodingError { return tr("error.badResponse") }
    // Same rule as Android's userFacingMessage: unknown errors get the dictionary fallback, the raw text goes to the log.
    networkLog.error("Unmapped error shown as fallback: \(String(describing: error), privacy: .public)")
    return fallback
}

/// 后端返回的统一信封：{ code, message, data }。code 0 才是成功。
private struct Envelope<T: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: T?
}

private struct Empty: Decodable {}

/// 两条登录路径共用一个结果形状。手机号那条回 `isNewUser`（号码没见过就建号），
/// 邮箱那条回 `mustBindPhone` 而没有 `isNewUser`——都做成可选，别为差一个字段拆两个类型。
struct LoginResult: Decodable {
    let sessionId: String
    let isNewUser: Bool?
    let mustBindPhone: Bool?
    let user: AccountUser
}

/// A cloud identity with explicit storage locations; legacy device/key snapshots remain valid.
struct ProjectLocation: Codable, Hashable, Sendable {
    let kind: String
    let deviceId: String
    let deviceName: String?
    let key: String
    let online: Bool?
    var archiveOnly: Bool? = nil
    var projectUid: String? = nil
    var projectType: String? = nil
    var owned: Bool? = nil
    var alias: String { deviceId + ":" + key }
}

struct RelayProject: Codable, Identifiable, Hashable, Sendable {
    let deviceId: String
    let deviceName: String?
    let key: String
    let name: String
    let projectUid: String?
    let locations: [ProjectLocation]?
    var isDefault: Bool? = nil
    var projectType: String? = nil

    init(deviceId: String, deviceName: String?, key: String, name: String,
         projectUid: String? = nil, locations: [ProjectLocation]? = nil, isDefault: Bool? = nil, projectType: String? = nil) {
        self.deviceId = deviceId; self.deviceName = deviceName; self.key = key; self.name = name
        self.projectUid = projectUid; self.locations = locations
        self.isDefault = isDefault; self.projectType = projectType
    }

    enum CodingKeys: String, CodingKey { case deviceId, deviceName, key, name, projectUid, locations, isDefault, projectType }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        projectUid = try c.decodeIfPresent(String.self, forKey: .projectUid)
        locations = try c.decodeIfPresent([ProjectLocation].self, forKey: .locations)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault)
        projectType = try c.decodeIfPresent(String.self, forKey: .projectType)
        // Persisted snapshots retain the original upload route, including after a failed attempt.
        if let device = try c.decodeIfPresent(String.self, forKey: .deviceId),
           let localKey = try c.decodeIfPresent(String.self, forKey: .key) {
            deviceId = device; key = localKey
            deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
        } else if let location = locations?.first(where: { $0.kind == "cloud" && $0.archiveOnly != true })
                    ?? locations?.first(where: { $0.kind == "desktop" && $0.online == true })
                    ?? locations?.first(where: { $0.kind == "desktop" }) ?? locations?.first {
            deviceId = location.deviceId; key = location.key; deviceName = location.deviceName
        } else {
            throw DecodingError.dataCorruptedError(forKey: .locations, in: c, debugDescription: "Project has no location")
        }
    }

    /// The account's cloud scratch project (临时项目): cloud-only, billed as persistent storage.
    var isScratch: Bool { isDefault == true || projectType == "SCRATCH" }

    var id: String { projectUid ?? legacyID }
    var legacyID: String { deviceId + ":" + key }
    var isCloud: Bool { deviceId == "cloud" }
    var aliases: Set<String> { Set((locations ?? []).map(\.alias) + [legacyID]) }
    func matches(_ other: RelayProject) -> Bool {
        if let uid = projectUid, let otherUid = other.projectUid { return uid == otherUid }
        return !aliases.isDisjoint(with: other.aliases)
    }
}

struct CodeOnly: Decodable {
    let code: Int
    let message: String?
    var kind: String? = nil
}

struct AccountUser: Decodable, Sendable {
    let id: Int
    let username: String
    let displayName: String
    let avatarUrl: String
    let role: String
}

actor API: ArchiveMoveServing {
    static let shared = API()

    /// 所有发往后端的请求都从这里起：当前区域的主机由调用方拼好传进来，这里补会话头与
    /// 语言头——后端据 `X-App-Language` 选报错语言（海外版 en-US，大陆版 zh-CN）。
    static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        if let sid = SessionStore.current { req.setValue(sid, forHTTPHeaderField: "X-Session-Id") }
        req.setValue(L10n.wireCode, forHTTPHeaderField: "X-App-Language")
        return req
    }

    private let session: URLSession

    /// `session` 只给测试注入桩协议用；App 内一律走 `shared`。
    init(session: URLSession? = nil) {
        self.session = session ?? {
            let c = URLSessionConfiguration.default
#if DEBUG
            if SubscriptionUITestSeed.isOn { c.protocolClasses = [SubscriptionUITestProtocol.self] }
#endif
            c.timeoutIntervalForRequest = 20
            c.waitsForConnectivity = true
            return URLSession(configuration: c)
        }()
    }

    // MARK: 登录

    func accountLogin(account: String, password: String) async throws -> LoginResult {
        let r = try await post("/api/auth/account-login", body: ["account": account, "password": password], as: LoginResult.self)
        guard let r, !r.sessionId.isEmpty, r.user.id > 0 else { throw APIError(message: tr("error.loginNoData")) }
        try await CloudEpoch.shared.accountChanged()
        try SessionStore.save(r.sessionId)
        return r
    }

    func sendLoginCode(phone: String) async throws {
        _ = try await post("/api/auth/sms-login/send-code",
                           body: ["phone": phone], as: Empty.self)
    }

    /// 邮箱验证码登录发码。**只对已注册且已验证邮箱的账号发信**——后端对未注册地址
    /// 同样返回成功（不发信），免得这个匿名端点变成账号枚举器。所以「点了没收到」
    /// 既可能是没注册，也可能是投递慢，界面上不能替后端断言是哪一种。
    func sendMailLoginCode(email: String) async throws {
        _ = try await post("/api/auth/mail-login/send-code",
                           body: ["email": email], as: Empty.self)
    }

    /// 注销账号：删掉云端这个账号及其全部数据。
    ///
    /// App Store 审核指南 5.1.1(v)：支持注册的 App 必须在 App 内提供删除账号。
    /// **只删云端**——手机本地的原图不动。这是取证工具，现场不可复现，替用户
    /// 把本地影像一并销毁不是清理是毁证；界面上会写明这一点。
    func deleteAccount() async throws {
        _ = try await post("/api/auth/account/delete", body: [:], as: Empty.self)
        SessionStore.clear()
    }

    /// 清会话只碰 Keychain，不需要进 actor 排队——登出必须是立刻生效的同步操作，
    /// 排在别的网络请求后面等于「点了登出还在登录状态」。
    nonisolated func logout() {
        SessionStore.clear()
    }

    // MARK: 项目与上传

    /// 账号级统一项目目录，裸数组；包含持久项目身份与实际存储位置。
    /// 桌面离线时目录仍可见，在线状态由 locations.online 表达。
    func myProjects() async throws -> [RelayProject] {
        try await getRaw("/api/mobile/catalog", as: [RelayProject].self)
    }

    /// 上传一件现场影像到中转区（POST /api/mobile/media，单步 multipart）。
    /// 幂等键是 clientMediaId：弱网重传、进程被杀重启都不会在中转区产生重复件，
    /// 所以这里不需要「先建记录再传字节」的两段式。
    func upload(item: CaptureItem, project: RelayProject, fileName: String,
                account: ArchiveMoveAccount? = nil, cloudGeneration: Int? = nil, progress: @Sendable @escaping (Double) -> Void) async throws {
        let uploadRevision: Int
        if let cloudGeneration { uploadRevision = cloudGeneration } else { uploadRevision = await CloudEpoch.shared.revision() }
        let baseURL = account?.baseURL ?? Backend.baseURL
        let sessionID = account?.sessionID ?? SessionStore.current
        if let binding = item.watchAccountBinding,
           binding != WatchAccountScope.binding(session: sessionID, baseURL: baseURL) {
            throw APIError(message: tr("watch.accountChanged"))
        }
        // Last line behind the queue's account gate (dev-board#2949): never send a capture with another account's session.
        // A watch-bound capture is owned by its watch binding alone (checked above), the same rule as the queue's.
        if account == nil, item.watchAccountBinding == nil, let scope = item.accountScope,
           scope != WatchAccountScope.stableBinding(session: sessionID, baseURL: baseURL) {
            throw APIError(message: tr("queue.otherAccount"))
        }
        var req = Self.request(baseURL.appendingPathComponent("/api/mobile/media"))
        req.setValue(sessionID, forHTTPHeaderField: "X-Session-Id")
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        let boundary = "awd-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let iso = ISO8601DateFormatter()
        // 三分支写死：录音落成 "video" 会被桌面端当录像归档，静默错档比报错更糟。
        let mediaType = switch item.kind {
        case .photo: "image"
        case .video: "video"
        case .audio: "audio"
        }
        let organizationScope = CaptureOrganizationStore.scope(baseURL: baseURL, sessionID: sessionID)
        let organizeWanted = account == nil && CaptureOrganizationStore.enabled(scope: organizationScope)
        // Separate consent for AI in the cloud (dev-board#2650): without it the capture is uploaded as usual, only not sorted.
        var organize = false
        if organizeWanted { organize = try await cloudConsent().state == .ok }
        let fields: [(String, String)] = [
            ("organize", organize ? "true" : "false"),
            ("deviceId", project.deviceId),
            ("projectKey", project.key),
            ("clientMediaId", item.effectiveClientMediaId.uuidString.lowercased()),
            ("fileName", fileName),
            ("mediaType", mediaType),
            ("capturedAt", iso.string(from: item.capturedAt)),
        ]

        // Asked before anything of the capture is prepared or sent, also on every retry (dev-board#484).
        if let permit = try await uploadPermit(baseURL: baseURL, sessionID: sessionID, project: project,
                                               mediaType: mediaType, cloudGeneration: uploadRevision) {
            req.setValue(permit, forHTTPHeaderField: "X-Upload-Permit")
        }

        // 用 fromFile 而不是把整份读进内存：现场录像几百 MB，读进内存会被系统杀掉。
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("up-\(UUID().uuidString)")
        try makeMultipartFile(at: tmp, boundary: boundary, fields: fields,
                              source: item.localURL, uploadName: fileName)
        defer { try? FileManager.default.removeItem(at: tmp) }

        progress(0.05)
        let frozen = try await CloudEpoch.shared.authorize(req, session: session, expectedGeneration: uploadRevision)
        let (data, resp) = try await session.upload(for: frozen, fromFile: tmp)
        progress(1)

        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let sc = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError(message: tr("error.uploadFailed", ["code": String(sc)]))
        }
        // 后端这条返回 {code,...}；code 非 0 也算失败
        if account != nil, (try? JSONDecoder().decode(CodeOnly.self, from: data)) == nil {
            throw APIError(message: tr("error.badResponse"))
        }
        if let env = try? JSONDecoder().decode(CodeOnly.self, from: data), env.code != 0 {
            throw APIError(message: env.message ?? tr("error.uploadRejected"), kind: env.kind)
        }
        struct OrganizationEnvelope: Decodable { let organization: CaptureOrganization? }
        let result = (try? JSONDecoder().decode(OrganizationEnvelope.self, from: data))?.organization
        await MainActor.run {
            // Sign-out/account deletion runs on this actor too: compare and persist without suspension.
            guard organizationScope == CaptureOrganizationStore.scope(),
                  FileManager.default.fileExists(atPath: item.localURL.path) else { return }
            if let result, result.state != "disabled" {
                CaptureOrganizationStore.save(result, id: item.effectiveClientMediaId, scope: organizationScope)
            } else if organizeWanted && !organize {
                CaptureOrganizationStore.save(CaptureOrganization(state: "failed", notice: tr("cloudConsent.needed")), id: item.effectiveClientMediaId, scope: organizationScope)
            } else if organize {
                CaptureOrganizationStore.save(result ?? CaptureOrganization(state: "unknown"), id: item.effectiveClientMediaId, scope: organizationScope)
            }
        }
    }

    /// Asks whether this project takes phone uploads now. Nil: a server from before permits (HTTP 404), upload as before.
    /// A refusal throws the server's message with its `kind`; any other failure is an ordinary failed upload.
    private func uploadPermit(baseURL: URL, sessionID: String?, project: RelayProject, mediaType: String,
                              cloudGeneration: Int) async throws -> String? {
        var request = Self.request(baseURL.appendingPathComponent("/api/mobile/media/permits"))
        request.setValue(sessionID, forHTTPHeaderField: "X-Session-Id")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "deviceId": project.deviceId, "projectKey": project.key, "mediaType": mediaType])
        let (data, response) = try await session.data(
            for: try await CloudEpoch.shared.authorize(request, session: session, expectedGeneration: cloudGeneration))
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 404 { return nil }
        guard (200...299).contains(status) else {
            throw APIError(message: tr("error.uploadFailed", ["code": String(status)]))
        }
        struct Answer: Decodable { let code: Int; let message: String?; let kind: String?; let permit: String? }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw APIError(message: tr("error.badResponse"))
        }
        guard answer.code == 0 else {
            throw APIError(message: answer.message ?? tr("error.uploadRejected"), kind: answer.kind)
        }
        guard let permit = answer.permit, !permit.isEmpty else { throw APIError(message: tr("error.badResponse")) }
        return permit
    }

    func verifiedAccount(sessionID: String, baseURL: URL) async throws -> AccountUser {
        var request = Self.request(baseURL.appendingPathComponent("/api/auth/me"))
        request.setValue(sessionID, forHTTPHeaderField: "X-Session-Id")
        let (data, response) = try await session.data(for: try await authorize(request))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let envelope = try? JSONDecoder().decode(Envelope<AccountUser>.self, from: data),
              envelope.code == 0, let user = envelope.data, user.id > 0 else {
            throw APIError(message: tr("error.unauthorized"))
        }
        return user
    }

    func registerMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply {
        let payload: [String: Any] = [
            "requestId": move.requestID.uuidString.lowercased(),
            "sourceClientMediaId": move.sourceClientMediaID.uuidString.lowercased(),
            "targetClientMediaId": move.targetClientMediaID.uuidString.lowercased(),
            "sourceDeviceId": move.source.deviceId, "sourceProjectKey": move.source.key,
            "targetDeviceId": move.target.deviceId, "targetProjectKey": move.target.key,
            "sha256": move.sha256, "fileSize": move.fileSize
        ]
        return try await moveRequest(path: "", method: "POST", body: JSONSerialization.data(withJSONObject: payload),
                                     account: account, registration: true)
    }

    func moveStatus(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply {
        try await moveRequest(path: "/" + move.requestID.uuidString.lowercased(), method: "GET", account: account)
    }

    func retryMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply {
        try await moveRequest(path: "/" + move.requestID.uuidString.lowercased() + "/retry", method: "POST", account: account)
    }

    func uploadMoveTarget(_ item: CaptureItem, move: ArchiveMove, account: ArchiveMoveAccount) async throws {
        var target = item
        target.remoteClientMediaId = move.targetClientMediaID
        target.watchAccountBinding = move.accountBinding
        try await upload(item: target, project: move.target, fileName: UploadQueue.fileName(for: target),
                         account: account) { _ in }
    }

    private struct MoveEnvelope: Decodable {
        let code: Int
        let message: String?
        let kind: String?
        let data: ArchiveMoveReply?
    }

    private func moveRequest(path: String, method: String, body: Data? = nil,
                             account: ArchiveMoveAccount, registration: Bool = false) async throws -> ArchiveMoveReply {
        var request = Self.request(account.baseURL.appendingPathComponent("/api/mobile/media/moves" + path))
        request.setValue(account.sessionID, forHTTPHeaderField: "X-Session-Id")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpMethod = method
        request.httpBody = body
        let (data, response) = try await session.data(for: try await authorize(request))
        guard let http = response as? HTTPURLResponse else { throw APIError(message: tr("error.badResponse")) }
        return try Self.decodeMoveResponse(data, statusCode: http.statusCode, registration: registration)
    }

    nonisolated static func decodeMoveResponse(_ data: Data, statusCode: Int,
                                               registration: Bool) throws -> ArchiveMoveReply {
        let envelope = try? JSONDecoder().decode(MoveEnvelope.self, from: data)
        // Never unlock an uncertain registration after a timeout, 5xx, malformed response,
        // or generic code=1: the transaction may already have committed on the server.
        if registration, (200...499).contains(statusCode),
           envelope?.code != 0, envelope?.kind == "MOVE_NOT_REGISTERED" {
            throw ArchiveMoveRegistrationRejected(message: envelope?.message ?? tr("queue.moveUnavailable"))
        }
        guard (200...299).contains(statusCode), let envelope,
              envelope.code == 0, let result = envelope.data else {
            throw APIError(message: envelope?.message ?? tr("queue.moveUnavailable"))
        }
        return result
    }

    struct MediaStatus: Decodable, Sendable {
        var projectUid: String? = nil
        var fileUid: String? = nil
        var fileId: Int64? = nil
        let clientMediaId: String
        let delivered: Bool
        let waitingSeconds: Int64
        /// 中转区到期时刻（ISO 本地时间字符串，仅未投递件有）。到期未取回即清理。
        let expiresAt: String?
    }

    struct MediaUsage: Decodable, Sendable {
        let usedBytes: Int64
        let quotaBytes: Int64
        var persistentUsedBytes: Int64? = nil
        var persistentQuotaBytes: Int64? = nil
        var persistentQuotaAvailable: Bool? = nil
        /// The server answers "not available", without a quota, when it could not read the account's plan: that is no answer.
        var persistentCloudWritable: CloudWritable {
            guard persistentQuotaAvailable != false, let quota = persistentQuotaBytes else { return .unknown }
            return quota > (persistentUsedBytes ?? 0) ? .yes : .no
        }
    }

    /// 云端中转区用量（GET /api/mobile/media/usage）。裸对象，无信封。
    func mediaUsage() async throws -> MediaUsage {
        try await getRaw("/api/mobile/media/usage", as: MediaUsage.self)
    }

    /// Only the server's own answer is yes or no; a failed request is `unknown`.
    func persistentCloudWritable() async -> CloudWritable {
        guard let usage = try? await mediaUsage() else { return .unknown }
        return usage.persistentCloudWritable
    }

    /// 影像投递状态：delivered = 桌面端已确认落盘（中转区已删）。裸数组。
    func mediaStatus(clientMediaIds: [String]) async throws -> [MediaStatus] {
        guard !clientMediaIds.isEmpty else { return [] }
        var comps = URLComponents(url: Backend.baseURL.appendingPathComponent("/api/mobile/media/status"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "clientMediaIds", value: clientMediaIds.joined(separator: ","))]
        let req = Self.request(comps.url!)
        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw APIError(message: tr("error.server", ["code": String((resp as? HTTPURLResponse)?.statusCode ?? -1)]))
        }
        do { return try JSONDecoder().decode([MediaStatus].self, from: data) }
        catch { throw APIError(message: tr("error.badResponse")) }
    }

    func cloudBillingState(policyVersion: String? = nil, resume: Bool = false) async throws -> PostpaidState {
        guard let accountSession = SessionStore.current, !accountSession.isEmpty else { throw APIError(message: tr("error.signInRequired")) }
        let accountBase = Backend.baseURL
        let request = try policyVersion.map { try jsonPost(resume ? "/api/mobile/billing/resume-cloud" : "/api/mobile/billing/postpaid-accept", body: ["policyVersion": $0]) }
            ?? Self.request(Backend.baseURL.appendingPathComponent("/api/mobile/billing/cloud-state"))
        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw APIError(message: tr("balance.unavailable"))
        }
        guard accountSession == SessionStore.current, accountBase == Backend.baseURL else { throw APIError(message: tr("files.error.closed")) }
        return try JSONDecoder().decode(PostpaidState.self, from: data)
    }

    // MARK: 账单

    /// 统一账户余额（dev-board#425，GET /api/mobile/billing/balance）。整数分，币种由部署站点决定。
    /// plan 是计费档位（`paid`/`free`），不是套餐名——不要把它直接渲染给用户。
    struct SandboxSubscription: Decodable, Sendable {
        let active: Bool
        let expiresAt: String?
        var expiryDate: Date? {
            guard let expiresAt else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: expiresAt) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: expiresAt)
        }
    }

    struct SubscriptionBalance: Decodable, Sendable {
        let active: Bool
        let availableCents: Int64
        let monthlyLimitCents: Int64
        let monthlyUsedCents: Int64
        let weeklyLimitCents: Int64
        let weeklyUsedCents: Int64
        var sandbox: Bool? = nil
        var sandboxSubscription: SandboxSubscription? = nil
    }

    struct BillingBalance: Decodable, Sendable {
        let balanceCents: Int64
        let currency: String
        let plan: String?
        var subscription: SubscriptionBalance? = nil
        /// 计费线：standard / circle / bqt。旧服务器没有这个字段时按 standard。
        var billingLine: String? = nil
    }

    /// 失败信封携带的机器可读判别位（dev-board#425 契约 `Envelope.kind`）。
    /// 一律按它分支，**禁止匹配 message 措辞**——message 经服务端 LangText 在英文部署下
    /// 会整条变成英文，硬编码中文串必然落空；code 也永远是 1，判 code 分不出这几种情况。
    enum BillingKind: String, Decodable, Sendable, CaseIterable {
        case disabled = "DISABLED"
        case unavailable = "UNAVAILABLE"
        case notConnected = "NOT_CONNECTED"
        case notFound = "NOT_FOUND"
        case rejected = "REJECTED"
        case reviewAccount = "REVIEW_ACCOUNT"
        case alreadyPaid = "ALREADY_PAID"
        case idempotencyConflict = "IDEMPOTENCY_CONFLICT"
    }

    /// 失败信封 {code, message, kind, outTradeNo}。kind/outTradeNo 缺席时 JSONDecoder
    /// 对可选字段的默认行为就是解成 nil（服务端 putIfPresent 对缺席键本就不出现在响应里）。
    private struct BillingEnvelope: Decodable {
        let code: Int
        let message: String?
        let kind: BillingKind?
        let outTradeNo: String?
    }

    /// 读余额的两种结果。**怎么渲染由 `balanceRowPlan` 决定，不在这里收窄**——
    /// 自从 iOS 有了充值入口（dev-board#426），NOT_CONNECTED 与 DISABLED / REVIEW_ACCOUNT
    /// 的呈现不再一样（前者要显示余额行 + 充值入口，见 dev-board#535），把 kind 提前拍平成
    /// 「显 / 不显」就再也分不出来了。kind 缺席（网络错误 / 解码失败 / 非 billing 专有的失败）
    /// 一律是 `.failed(nil)`，按瞬时故障走 balance.unavailable——绝不能显示成「没有账户」或「余额 0」。
    enum BillingBalanceResult: Sendable {
        case ok(BillingBalance)
        case failed(BillingKind?)
    }

    /// 余额那一行与充值入口的渲染方案。
    struct BalanceRowPlan: Equatable, Sendable {
        let showRow: Bool
        let showRecharge: Bool
        /// 余额行的文案键；nil 表示这一行不渲染文案（整行不渲染，或成功路径直接显示金额）
        let textKey: String?
    }

    /// 余额拉失败时该怎么渲染，唯一来源是 contract/schema/billing.schema.json 的 UI 映射
    /// （一律按 kind 分支，**禁止匹配 message 措辞**）。与小程序 utils/money.ts 的
    /// `balanceRowForError` 同一张表，逐条对齐：
    ///  - DISABLED / REVIEW_ACCOUNT：整行不渲染、入口一并收起（本部署没开通 / 审核演示账号，
    ///    审核员看到的必须是干净的设置页）；
    ///  - NOT_CONNECTED：有真实支付通道的端（iOS 是 iap）渲染余额行 + balance.notConnected +
    ///    **充值入口照常可见**——触发它的正是还没有统一账户、最该去充值把账户开出来的那批人，
    ///    连入口一起藏掉就等于界面上找不到充值口（dev-board#535）；没有充值通道的端整行不渲染；
    ///  - 其余（含 kind 缺席）：显示 balance.unavailable，入口保持可见——读不到余额不代表下不了单。
    static func balanceRowPlan(kind: BillingKind?, canRecharge: Bool) -> BalanceRowPlan {
        switch kind {
        case .disabled, .reviewAccount:
            return BalanceRowPlan(showRow: false, showRecharge: false, textKey: nil)
        case .notConnected:
            return canRecharge
                ? BalanceRowPlan(showRow: true, showRecharge: true, textKey: "balance.notConnected")
                : BalanceRowPlan(showRow: false, showRecharge: false, textKey: nil)
        default:
            return BalanceRowPlan(showRow: true, showRecharge: canRecharge, textKey: "balance.unavailable")
        }
    }

    /// 判读裸响应或失败信封——这是 `billingBalance()` 真正在用的判读逻辑，抽成静态函数
    /// 是为了让契约夹具测试能直接驱动它（二轮复审 N4：以前测试文件里另外声明了一份
    /// `struct Envelope` 自己解码，这段判读代码一行测试都没有覆盖过，改坏了也不会有测试变红；
    /// 见 `ContractFixturesTests.testBillingBalanceKindMappingFixtures` 与
    /// `testBillingBalanceDecodeFixtures`）。
    static func decodeBillingBalance(status: Int, data: Data) -> BillingBalanceResult {
        guard (200...299).contains(status) else { return .failed(nil) }
        // 先探 code 字段：出现即失败信封，没有才当裸对象解。反过来先按 BillingBalance
        // 硬解会在信封响应上报「缺字段」解码错误，而不是干净地落到失败分支。
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["code"] != nil {
            return .failed((try? JSONDecoder().decode(BillingEnvelope.self, from: data))?.kind)
        }
        guard let balance = try? JSONDecoder().decode(BillingBalance.self, from: data) else {
            return .failed(nil)
        }
        return .ok(balance)
    }

    /// 裸对象或失败信封共用同一个 200；判读逻辑在 `decodeBillingBalance`（可测）。
    func billingBalance() async throws -> BillingBalanceResult {
        let req = Self.request(Backend.baseURL.appendingPathComponent("/api/mobile/billing/balance"))
        let (data, resp) = try await send(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        return Self.decodeBillingBalance(status: status, data: data)
    }

    /// For the "no cloud access" sentence; a balance that cannot be read never fails the page.
    func billingEntry() async -> PostpaidEntry {
#if DEBUG
        if Shot.isOn || PersonalUITestSeed.isOn { return .unknown }
#endif
        guard AccountRegion.current.billingEnabled, SessionStore.current != nil,
              case .ok(let balance)? = try? await billingBalance() else { return .unknown }
        return postpaidEntry(balance)
    }

    // MARK: 云端功能用 AI 的单独同意（dev-board#2650）

    struct CloudConsent: Decodable, Sendable, Equatable {
        /// ask: not answered yet. blocked: said no. ok: go ahead (agreed, or the models used stay in mainland China).
        enum State: String, Decodable, Sendable { case ask, blocked, ok }
        enum Answer: String, Decodable, Sendable { case yes, no, none = "" }
        let state: State
        let answer: Answer
    }

    func cloudConsent() async throws -> CloudConsent { try await cloudConsent(method: "GET") }
    func setCloudConsent(_ agree: Bool) async throws -> CloudConsent { try await cloudConsent(method: agree ? "POST" : "DELETE") }

    private func cloudConsent(method: String) async throws -> CloudConsent {
#if DEBUG
        if CloudConsentUITestSeed.isOn { return await CloudConsentUITestSeed.reply(to: method) }
#endif
        var req = Self.request(Backend.baseURL.appendingPathComponent("/api/mobile/ai-consent"))
        req.httpMethod = method
        let (data, resp) = try await send(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        // A server without this address has no such question.
        if method == "GET", status == 404 { return CloudConsent(state: .ok, answer: .none) }
        struct Reply: Decodable { let code: Int; let message: String?; let data: CloudConsent? }
        guard (200...299).contains(status), let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw APIError(message: tr("error.server", ["code": String(status)]))
        }
        guard reply.code == 0, let consent = reply.data else { throw APIError(message: reply.message ?? tr("error.badResponse")) }
        return consent
    }

    // MARK: 充值（iOS 内购，dev-board#426）

    /// 业务失败信封（code 1 + kind）。`kind` 是**机器可读判别位**，调用方一律按它分支；
    /// `message` 已由服务端 LangText 出成可读话术，原样展示即可，绝不按措辞匹配。
    struct BillingError: UserFacingError, Sendable {
        let message: String
        let kind: BillingKind?
        /// 只有 ALREADY_PAID / IDEMPOTENCY_CONFLICT 会带：App 被杀、本地没存下单号时靠它恢复。
        let outTradeNo: String?
        var errorDescription: String? { message }
    }

    /// 充值单。契约见 contract/schema/billing.schema.json 的 recharge 段：
    /// **不适用的键在响应里不出现，解码后一律是 nil，不是空串**。
    /// present=native 是 iOS 内购（服务端只建单，钱走 StoreKit），此时只有 appAccountToken 有值。
    struct RechargeOrder: Equatable, Sendable {
        let present: String
        let outTradeNo: String
        let amountCents: Int
        let codeUrl: String?
        let qrCode: String?
        let redirectUrl: String?
        let signData: String?
        let paySig: String?
        let signature: String?
        /// present=native 必有：UUID，官网建单时落进 orders.providerRef。端上原样传给
        /// `Product.PurchaseOption.appAccountToken`——StoreKit 2 只有这一个字段能可靠原样
        /// 回到 JWS 里，这笔单与那笔交易全靠它挂钩。
        let appAccountToken: String?
    }

    /// 服务端裸响应原文。可选键缺席时 JSONDecoder 解成 nil，正是契约要的。
    private struct RawRechargeOrder: Decodable {
        let present: String
        let outTradeNo: String
        let amountCents: Int
        let codeUrl: String?
        let qrCode: String?
        let redirectUrl: String?
        let signData: String?
        let paySig: String?
        let signature: String?
        let appAccountToken: String?
    }

    struct RechargeStatus: Decodable, Equatable, Sendable {
        let status: String
        let paid: Bool
        let amountCents: Int
    }

    /// 空串也当缺席（与小程序 `decodeRechargeOrder` 的 `optional()` 同口径）：
    /// 契约钉的是「缺席 → null，不是空串」，上游万一出了空串也不该被当成有值。
    private static func nonEmpty(_ v: String?) -> String? {
        guard let v, !v.isEmpty else { return nil }
        return v
    }

    /// 裸对象成功 / 信封失败共用同一个 200，先探 `code` 字段分流。返回 nil 表示不是失败信封。
    private static func billingFailure(status: Int, data: Data) -> BillingError? {
        guard (200...299).contains(status) else {
            return BillingError(message: tr("recharge.failed"), kind: nil, outTradeNo: nil)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["code"] != nil else { return nil }
        let env = try? JSONDecoder().decode(BillingEnvelope.self, from: data)
        return BillingError(message: env?.message ?? tr("recharge.failed"),
                            kind: env?.kind, outTradeNo: env?.outTradeNo)
    }

    /// 下单响应的判读。抽成静态函数是为了让契约夹具直接驱动它
    /// （见 `ContractFixturesTests.testRechargeOrderDecodeFixtures`）。
    static func decodeRechargeOrder(status: Int, data: Data) throws -> RechargeOrder {
        if let failure = billingFailure(status: status, data: data) { throw failure }
        guard let raw = try? JSONDecoder().decode(RawRechargeOrder.self, from: data) else {
            throw BillingError(message: tr("recharge.failed"), kind: nil, outTradeNo: nil)
        }
        return RechargeOrder(present: raw.present, outTradeNo: raw.outTradeNo, amountCents: raw.amountCents,
                             codeUrl: nonEmpty(raw.codeUrl), qrCode: nonEmpty(raw.qrCode),
                             redirectUrl: nonEmpty(raw.redirectUrl), signData: nonEmpty(raw.signData),
                             paySig: nonEmpty(raw.paySig), signature: nonEmpty(raw.signature),
                             appAccountToken: nonEmpty(raw.appAccountToken))
    }

    /// 查单与确认到账共用同一个 RechargeStatus 形状（所以契约里 confirm 不另起夹具段）。
    static func decodeRechargeStatus(status: Int, data: Data) throws -> RechargeStatus {
        if let failure = billingFailure(status: status, data: data) { throw failure }
        guard let s = try? JSONDecoder().decode(RechargeStatus.self, from: data) else {
            throw BillingError(message: tr("recharge.failed"), kind: nil, outTradeNo: nil)
        }
        return s
    }

    /// POST /api/mobile/billing/recharge 的请求体。**channel=appstore 时不带 wxCode**
    /// （那是小程序虚拟支付换 openid + session_key 用的，内购这条路上根本没有微信）。
    /// idempotencyKey 由客户端生成并**先落盘再发**，服务端不代生成。
    static func rechargeBody(channel: String, productId: String,
                             amountCents: Int, idempotencyKey: String) -> [String: Any] {
        ["channel": channel, "productId": productId,
         "amountCents": amountCents, "idempotencyKey": idempotencyKey]
    }

    /// POST /api/mobile/billing/recharge/confirm 的请求体。
    /// outTradeNo **可省**：App 被杀后重放未完成交易时本地可能没存下单号，官网用 JWS 里的
    /// appAccountToken 反查 providerRef；省掉时这个键不能出现（不是空串）。
    static func confirmBody(outTradeNo: String?, signedTransaction: String) -> [String: Any] {
        var body: [String: Any] = ["signedTransaction": signedTransaction]
        if let outTradeNo, !outTradeNo.isEmpty { body["outTradeNo"] = outTradeNo }
        return body
    }

    private func jsonPost(_ path: String, body: [String: Any]) throws -> URLRequest {
        var req = Self.request(Backend.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// 建单。此时**还没有付钱**：服务端只落一笔 pending 单并给回 appAccountToken。
    func billingRecharge(channel: String, productId: String,
                         amountCents: Int, idempotencyKey: String) async throws -> RechargeOrder {
        let req = try jsonPost("/api/mobile/billing/recharge",
                               body: Self.rechargeBody(channel: channel, productId: productId,
                                                       amountCents: amountCents, idempotencyKey: idempotencyKey))
        let (data, resp) = try await send(req)
        return try Self.decodeRechargeOrder(status: (resp as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    /// 把已验签交易的 JWS 交给服务端验签入账。**只有它回 paid 才可以 finish 这笔交易**——
    /// 提前 finish 等于用户付了钱而我们永久失去入账凭据（design §4 客户端顺序）。
    func billingRechargeConfirm(outTradeNo: String?, signedTransaction: String) async throws -> RechargeStatus {
        let req = try jsonPost("/api/mobile/billing/recharge/confirm",
                               body: Self.confirmBody(outTradeNo: outTradeNo, signedTransaction: signedTransaction))
        let (data, resp) = try await send(req)
        return try Self.decodeRechargeStatus(status: (resp as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    struct SubscriptionCapability: Decodable, Sendable {
        let available: Bool
        let productId: String
    }

    func subscriptionCapability() async throws -> SubscriptionCapability {
        let (data, response) = try await send(Self.request(Backend.baseURL.appendingPathComponent("/api/mobile/billing/subscription/appstore/capability")))
        if let failure = Self.billingFailure(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data) { throw failure }
        return try JSONDecoder().decode(SubscriptionCapability.self, from: data)
    }

    struct SubscriptionPurchase: Decodable, Sendable {
        let productId: String
        let appAccountToken: UUID
    }

    struct SubscriptionConfirmation: Decodable, Sendable {
        let status: String
        var confirmed: Bool { status == "CONFIRMED" }
    }

    static func decodeSubscriptionPurchase(status: Int, data: Data) throws -> SubscriptionPurchase {
        if let failure = billingFailure(status: status, data: data) { throw failure }
        return try JSONDecoder().decode(SubscriptionPurchase.self, from: data)
    }

    static func decodeSubscriptionConfirmation(status: Int, data: Data) throws -> SubscriptionConfirmation {
        if let failure = billingFailure(status: status, data: data) { throw failure }
        return try JSONDecoder().decode(SubscriptionConfirmation.self, from: data)
    }

    func prepareSubscription() async throws -> SubscriptionPurchase {
        let (data, response) = try await send(jsonPost("/api/mobile/billing/subscription/appstore/prepare", body: [:]))
        return try Self.decodeSubscriptionPurchase(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    func confirmSubscription(signedTransaction: String) async throws -> SubscriptionConfirmation {
        let (data, response) = try await send(jsonPost("/api/mobile/billing/subscription/appstore/confirm", body: ["signedTransaction": signedTransaction]))
        return try Self.decodeSubscriptionConfirmation(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    /// 查单。确认链路断了（比如 confirm 超时）时还能靠它看到到账结果。
    func billingRechargeStatus(outTradeNo: String) async throws -> RechargeStatus {
        var comps = URLComponents(url: Backend.baseURL.appendingPathComponent("/api/mobile/billing/recharge/status"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "outTradeNo", value: outTradeNo)]
        let req = Self.request(comps.url!)
        let (data, resp) = try await send(req)
        return try Self.decodeRechargeStatus(status: (resp as? HTTPURLResponse)?.statusCode ?? -1, data: data)
    }

    /// 把 multipart 信封写成磁盘文件，避免整份载荷进内存。
    /// 文本字段在前、文件在后——服务端流式解析时先拿到寻址字段。
    private nonisolated func makeMultipartFile(at dst: URL, boundary: String,
                                               fields: [(String, String)],
                                               source: URL, uploadName: String) throws {
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let h = try FileHandle(forWritingTo: dst)
        defer { try? h.close() }
        for (name, value) in fields {
            let part = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
            try h.write(contentsOf: Data(part.utf8))
        }
        let head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(uploadName)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        try h.write(contentsOf: Data(head.utf8))
        let r = try FileHandle(forReadingFrom: source)
        defer { try? r.close() }
        while let chunk = try r.read(upToCount: 1 << 20), !chunk.isEmpty {
            try h.write(contentsOf: chunk)
        }
        try h.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    // MARK: 传输

    /// 裸响应（无信封）的 GET。
    private func getRaw<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let req = Self.request(Backend.baseURL.appendingPathComponent(path))
        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw APIError(message: tr("error.server", ["code": String((resp as? HTTPURLResponse)?.statusCode ?? -1)]))
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw APIError(message: tr("error.badResponse")) }
    }

    /// 裸响应（无信封）的 POST。
    private func postRaw<T: Decodable>(_ path: String, body: [String: Any],
                                       as type: T.Type) async throws -> T {
        var req = Self.request(Backend.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw APIError(message: tr("error.server", ["code": String((resp as? HTTPURLResponse)?.statusCode ?? -1)]))
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw APIError(message: tr("error.badResponse")) }
    }

    private func authorize(_ request: URLRequest) async throws -> URLRequest {
        let current = SessionStore.current
        let base = Backend.baseURL
        let result = try await CloudEpoch.shared.authorize(request, session: session)
        guard current == SessionStore.current, base == Backend.baseURL else { throw APIError(message: tr("files.error.closed")) }
        return result
    }

    private func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: try await authorize(req)) }
        catch { throw APIError(message: tr("error.network")) }
    }

    private func post<T: Decodable>(_ path: String,
                                    body: [String: String],
                                    as type: T.Type) async throws -> T? {
        var req = Self.request(Backend.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: try await authorize(req))
        } catch {
            // 网络层失败要与业务失败分开说。用户看到「验证码错误」和看到
            // 「连不上服务器」会做完全不同的事。
            throw APIError(message: tr("error.network"))
        }

        guard let http = resp as? HTTPURLResponse else {
            throw APIError(message: tr("error.badResponse"))
        }
        guard (200...299).contains(http.statusCode) else {
            throw APIError(message: tr("error.server", ["code": String(http.statusCode)]))
        }

        let env: Envelope<T>
        do {
            env = try JSONDecoder().decode(Envelope<T>.self, from: data)
        } catch {
            throw APIError(message: tr("error.badResponse"))
        }
        guard env.code == 0 else {
            throw APIError(message: env.message ?? tr("error.generic"))
        }
        return env.data
    }
}
