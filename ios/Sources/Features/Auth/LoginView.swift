import SwiftUI
import UIKit

/// Regional account methods remain shared with the login-method tests.
enum LoginMethod: Equatable, Sendable {
    case phone, email

    /// 该区域能用哪几种方式，按界面上的顺序。国际站没有短信通道，只剩邮箱。
    static func available(in region: AccountRegion) -> [LoginMethod] {
        region.allowsPhoneLogin ? [.phone, .email] : [.email]
    }

    /// 进门先看见哪一种。
    ///
    /// 国际区只有邮箱，没得选。大陆区保持原样：按包名定——短信通道只有阿里云的
    /// 大陆签名，**发不到境外号码**，非大陆包默认邮箱，免得海外用户一进门就对着
    /// 一个填不了的手机号框；大陆包默认手机号。
    static func defaultMethod(in region: AccountRegion, bundleID: String?) -> LoginMethod {
        guard region.allowsPhoneLogin else { return .email }
        return bundleID == ContractBrand.bundleID ? .phone : .email
    }
}

/// Only a flow marker crosses to the browser; never put the entered identity or password in a URL.
func accountFlowURL(region: AccountRegion, method: LoginMethod, flow: String) -> URL {
    let host = region.site.shortWeb + (region == .intl ? "/en/account" : "/zh/account")
    let selectedFlow = flow == "reset" ? "reset" : "register"
    let migration = region == .cn && method == .email ? "&legacyEmail=1" : ""
    return URL(string: host + "?flow=" + selectedFlow + migration)!
}

/// Password sign-in uses the same account authority as desktop and website.
struct LoginView: View {
    private enum Field: Hashable { case identity, password }
    private static let fieldsAnchor = "login.fields"

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: Field?
    @State private var pendingKeyboardScroll = false
    @State private var region: AccountRegion = .current
    @State private var method = LoginMethod.defaultMethod(in: .current, bundleID: Bundle.main.bundleIdentifier)
    @State private var identity = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    /// User Agreement and Privacy Policy, ticked by the user on every sign-in (same as Android).
    @State private var agreed = false

    private var compactHeight: Bool { verticalSizeClass == .compact }
    private var canSubmit: Bool {
        !busy && !identity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    var body: some View {
        let hasMethodPicker = LoginMethod.available(in: region).count > 1
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Region and language are quiet menus on one line above the title, not controls competing with it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: T.Sp.s3) {
                            if ContractCapabilities.intlAccount && AccountRegion.offered.count > 1 { regionMenu }
                            Spacer(minLength: T.Sp.s3)
                            languageMenu
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            if ContractCapabilities.intlAccount && AccountRegion.offered.count > 1 { regionMenu }
                            languageMenu
                        }
                    }
                    .padding(.bottom, compactHeight ? T.Sp.s2 : T.Sp.s5)
                    PageHeading(text: tr("login.title"))
                        .padding(.bottom, hasMethodPicker ? (compactHeight ? T.Sp.s3 : T.Sp.s6) : (compactHeight ? T.Sp.s1 : T.Sp.s3))
                    if hasMethodPicker {
                        Picker(tr("login.title"), selection: $method) {
                            Text(tr("login.phone")).tag(LoginMethod.phone)
                            Text(tr("login.email")).tag(LoginMethod.email)
                        }
                        .pickerStyle(.segmented).disabled(busy)
                        .padding(.bottom, T.Sp.s1)
                    }
                    VStack(spacing: T.Sp.s3) {
                        TextField(tr(method == .phone ? "login.phonePlaceholder" : "login.emailPlaceholder"), text: $identity,
                                  prompt: Text(tr(method == .phone ? "login.phonePlaceholder" : "login.emailPlaceholder")).foregroundStyle(T.LD.fgFaint))
                            .keyboardType(method == .phone ? .phonePad : .emailAddress)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focusedField, equals: .identity)
                            .onSubmit { focusedField = .password }
                            .fieldBox()
                            .disabled(busy).accessibilityIdentifier("login.identity")
                        SecureField(tr("login.passwordPlaceholder"), text: $password,
                                    prompt: Text(tr("login.passwordPlaceholder")).foregroundStyle(T.LD.fgFaint))
                            .textContentType(.password)
                            .submitLabel(.go)
                            .focused($focusedField, equals: .password)
                            .onSubmit { if canSubmit { Task { await signIn() } } }
                            .fieldBox()
                            .disabled(busy).accessibilityIdentifier("login.password")
                    }
                    .padding(.top, compactHeight ? T.Sp.s2 : T.Sp.s3)
                    .id(Self.fieldsAnchor)
                    agreementRow
                        .padding(.top, T.Sp.s3)
                    if let error = MaintenanceState.shared.text(error) {
                        StatusLine(text: error, isError: true)
                            .accessibilityIdentifier("login.error")
                            .padding(.top, T.Sp.s1)
                            .transition(.opacity)
                    }
                    Button { Task { await signIn() } } label: {
                        BusyLabel(title: tr("login.title"), busy: busy)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("login.submit")
                    .padding(.top, T.Sp.s5)
                    // Account setup happens on the website: two text buttons, then the one line that says how.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: T.Sp.s5) { accountLinks }
                        VStack(alignment: .leading, spacing: 0) { accountLinks }
                    }
                    .padding(.top, T.Sp.s3)
                    Text(tr(region == .cn && method == .email ? "login.legacyEmailHint" : "login.webHint"))
                        .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.top, compactHeight ? T.Sp.s1 : T.Sp.s3)
                .padding(.bottom, T.Sp.s8)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .animation(T.A.arrive, value: error)
            }
            .background(T.LD.page.ignoresSafeArea())
            .accessibilityIdentifier("login.scroll")
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: focusedField) { previous, current in
                guard compactHeight else {
                    pendingKeyboardScroll = false
                    return
                }
                if current != nil {
                    if previous == nil {
                        pendingKeyboardScroll = true
                        scrollFieldsIntoView(using: proxy)
                    }
                } else {
                    pendingKeyboardScroll = false
                }
            }
            .onChange(of: verticalSizeClass) { _, newValue in
                if newValue == .compact, focusedField != nil {
                    scrollFieldsIntoView(using: proxy)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard compactHeight, focusedField != nil, pendingKeyboardScroll else { return }
                pendingKeyboardScroll = false
                scrollFieldsIntoView(using: proxy)
            }
        }
        .onChange(of: region) { _, value in
            model.switchRegion(to: value)
            method = LoginMethod.defaultMethod(in: value, bundleID: Bundle.main.bundleIdentifier)
            clearInputs()
        }
        .onChange(of: method) { _, _ in clearInputs() }
    }

    private func scrollFieldsIntoView(using proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(Self.fieldsAnchor, anchor: .top)
        } else {
            withAnimation(T.A.arrive) {
                proxy.scrollTo(Self.fieldsAnchor, anchor: .top)
            }
        }
    }

    private var regionMenu: some View {
        Menu {
            Picker(tr("login.region.a11y"), selection: $region) {
                ForEach(AccountRegion.offered, id: \.self) { r in Text(tr(r.labelKey)).tag(r) }
            }
        } label: {
            menuLabel(tr(region.labelKey))
        }
        .disabled(busy)
        .accessibilityLabel(tr("login.region.a11y"))
        .accessibilityValue(tr(region.labelKey))
        .accessibilityIdentifier("login.region")
    }

    /// The same menu as the account sheet's language row: follow the phone, or one of the 20 languages.
    private var languageMenu: some View {
        Menu {
            Picker(tr("settings.language"), selection: Binding(
                get: { L10n.preference },
                set: { L10n.selectLanguage($0, region: region) }
            )) {
                Text(tr("settings.languageFollowSystem")).tag(L10n.systemPreference)
                ForEach(L10n.supportedLocales) { loc in
                    Text(loc.nativeName).tag(loc.code)
                }
            }
        } label: {
            menuLabel(L10n.supportedLocales.first { $0.code == L10n.preference }?.nativeName ?? tr("settings.languageFollowSystem"), icon: "globe")
        }
        .disabled(busy)
        .accessibilityLabel(tr("settings.language"))
        .accessibilityIdentifier("login.language")
    }

    private func menuLabel(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: T.Sp.s1) {
            if let icon { Image(systemName: icon).accessibilityHidden(true) }
            Text(text).fixedSize()
            Chevron(symbol: "chevron.up.chevron.down")
        }
        .font(T.F.body())
        .foregroundStyle(T.LD.fgMuted)
        .frame(minHeight: T.touchMin)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var accountLinks: some View {
        Button(tr("login.register")) { openAccountFlow("register") }
            .buttonStyle(TextButtonStyle()).disabled(busy).accessibilityIdentifier("login.register")
        Button(tr("login.forgotPassword")) { openAccountFlow("reset") }
            .buttonStyle(TextButtonStyle()).disabled(busy).accessibilityIdentifier("login.reset")
    }

    /// One line when it fits; otherwise the links wrap under the checkbox (long languages, large text).
    private var agreementRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: T.Sp.s3) { agreeToggle; agreementLinks }
            VStack(alignment: .leading, spacing: 0) { agreeToggle; HStack(spacing: T.Sp.s4) { agreementLinks }.padding(.leading, 30) }
            VStack(alignment: .leading, spacing: 0) { agreeToggle; VStack(alignment: .leading, spacing: 0) { agreementLinks } }
        }
    }

    private var agreeToggle: some View {
        Button { agreed.toggle(); if agreed { error = nil } } label: {
            HStack(spacing: T.Sp.s2) {
                Image(systemName: agreed ? "checkmark.square.fill" : "square")
                    .font(T.F.lead()).foregroundStyle(agreed ? T.LD.accentText : T.LD.fgFaint)
                    .contentTransition(.symbolEffect(.replace))
                Text(tr("login.consent")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
            }
            .frame(minHeight: T.touchMin).contentShape(Rectangle())
        }
        .buttonStyle(PressFeedbackStyle()).disabled(busy)
        .sensoryFeedback(.selection, trigger: agreed)
        .accessibilityAddTraits(agreed ? .isSelected : [])
        .accessibilityIdentifier("login.agree")
    }

    @ViewBuilder private var agreementLinks: some View {
        Button(tr("login.terms")) { openURL(region.termsURL) }
            .buttonStyle(TextButtonStyle(font: T.F.body())).disabled(busy).accessibilityIdentifier("login.terms")
        Button(tr("privacy.policy")) { openURL(region.privacyURL) }
            .buttonStyle(TextButtonStyle(font: T.F.body())).disabled(busy).accessibilityIdentifier("login.privacy")
    }

    private func clearInputs() { identity = ""; password = ""; error = nil }

    private func openAccountFlow(_ flow: String) {
        password = ""; error = nil
        let url = accountFlowURL(region: region, method: method, flow: flow)
        openURL(url) { accepted in if !accepted { error = tr("login.webError") } }
    }

    private func signIn() async {
        guard !busy else { return }
        guard agreed else { error = tr("login.consentRequired"); return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let account = identity.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = try await API.shared.accountLogin(account: account, password: password)
            password = ""
            await model.didLogin(result)
        } catch { self.error = userFacingMessage(for: error) }
    }
}
