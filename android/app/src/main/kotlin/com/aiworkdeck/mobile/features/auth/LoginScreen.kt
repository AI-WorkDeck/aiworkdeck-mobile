package com.aiworkdeck.mobile.features.auth

import com.aiworkdeck.mobile.design.readableWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Icon
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.text.input.ImeAction
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.FormField
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.size
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.Segmented
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.input.KeyboardType
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.mobileTermsUrl
import com.aiworkdeck.contract.ContractCapabilities
import androidx.compose.foundation.layout.width
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.launch

internal enum class Method { Phone, Email }

/** 这个区域能用哪几种登录方式。国际站没有短信通道，只剩邮箱（dev-board#837）。 */
internal fun loginMethods(region: AccountRegion): List<Method> =
    if (region.allowsPhoneLogin) Method.entries.toList() else listOf(Method.Email)

/** 进登录页（或切了区域）时默认选中的方式：大陆站照旧先手机号，国际站只有邮箱。 */
internal fun defaultMethod(region: AccountRegion): Method = loginMethods(region).first()

/** Fixed origins and a non-identifying marker; no entered credentials leave in browser URLs. */
internal fun accountFlowUrl(region: AccountRegion, method: Method, flow: String, flavor: String): String {
    val host = if (flavor == "intl") {
        if (region == AccountRegion.intl) region.site.shortWeb + "/mobile-account/en" else region.site.web + "/mobile-account/zh"
    } else region.site.shortWeb + (if (region == AccountRegion.intl) "/en/account" else "/zh/account")
    val selectedFlow = if (flow == "reset") "reset" else "register"
    val migration = if (region == AccountRegion.cn && method == Method.Email) "&legacyEmail=1" else ""
    return "$host?flow=$selectedFlow$migration&site=${region.raw}"
}

/**
 * 密码登录（与桌面端、官网同一个账号体系）。版式对齐 iOS `LoginView`：
 * 区域分段 + 语言 → 标题与说明 → 登录方式分段 → 账号/密码 → 协议勾选（国内商店要求，未勾选不能登录或注册）
 * → 登录按钮 → 首次使用、忘记密码 → 说明。
 * 审核员与普通用户一样用账号密码登录，不再有单独的「应用商店审核」入口（2026-11-12）。
 */
@Composable
fun LoginScreen(model: AppModel) {
    val backend = ServiceLocator.backend
    val scope = rememberCoroutineScope()
    val uriHandler = androidx.compose.ui.platform.LocalUriHandler.current
    var region by remember { mutableStateOf(ServiceLocator.prefs.accountRegion) }
    var method by remember { mutableStateOf(defaultMethod(region)) }
    var identity by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var agreementsAccepted by remember { mutableStateOf(false) }
    var showLanguagePicker by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }
    fun clearInputs() { identity = ""; password = ""; error = null }
    fun openFlow(flow: String) {
        if (!agreementsAccepted) { error = tr("login.consentRequired"); return }
        password = ""; error = null
        runCatching { uriHandler.openUri(accountFlowUrl(region, method, flow, BuildConfig.FLAVOR)) }.onFailure { error = tr("login.webError") }
    }
    fun signIn() {
        if (busy) return
        if (!agreementsAccepted) { error = tr("login.consentRequired"); return }
        busy = true; error = null
        scope.launch {
            if (com.aiworkdeck.mobile.ScreenshotMode.walkthrough) {
                kotlinx.coroutines.delay(220)
                password = ""
                model.completeWalkthroughLogin()
                busy = false
                return@launch
            }
            try { val result = backend.accountLogin(identity.trim(), password); password = ""; model.didLogin(result) }
            catch (e: Exception) { error = userFacingMessage(e) }
            finally { busy = false }
        }
    }
    LightStatusBar()
    // Spec 5 (login): `page`, 20 margins, the title as display, fields on `raised` (radius md, 50 high), one primary
    // button, legal links and account links as text buttons. With the keyboard up the page scrolls so the focused
    // field and the sign-in button stay in view (the activity resizes for the keyboard; safeDrawing includes it).
    val form = remember { androidx.compose.foundation.relocation.BringIntoViewRequester() }
    val ime = androidx.compose.foundation.layout.WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current)
    var editing by remember { mutableStateOf(false) }
    LaunchedEffect(ime, editing) { if (editing && ime > 0) { kotlinx.coroutines.delay(60); form.bringIntoView() } }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding().verticalScroll(rememberScrollState()).readableWidth()
        .padding(horizontal = Tk.Sp.s5).padding(bottom = Tk.Sp.s6)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween) {
            if (ContractCapabilities.intlAccount && AccountRegion.offered.size > 1) {
                Segmented(AccountRegion.offered.map { it to tr(it.labelKey) }, region, enabled = !busy,
                    a11yLabel = tr("login.region.a11y"), modifier = Modifier.weight(1f, fill = false).widthIn(max = 280.dp)) {
                    region = model.switchAccountRegion(); method = defaultMethod(region); clearInputs()
                }
            } else Spacer(Modifier.weight(1f))
            val languageLabel = tr("settings.language")
            Row(Modifier.heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = !busy, role = Role.Button) { showLanguagePicker = true }
                .semantics(mergeDescendants = true) { contentDescription = languageLabel + " " + L10n.currentDisplayName }
                .padding(start = Tk.Sp.s2, end = Tk.Sp.s1), verticalAlignment = Alignment.CenterVertically) {
                Text(L10n.currentDisplayName, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1)
                Icon(painterResource(R.drawable.ic_expand), contentDescription = null, tint = Tk.L.fgFaint, modifier = Modifier.size(20.dp))
            }
        }
        Text(tr("login.title"), style = Fonts.display(), color = Tk.L.fg, modifier = Modifier.padding(top = Tk.Sp.s6).semantics { heading() })
        Text(tr("login.passwordHint"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s2))
        if (loginMethods(region).size > 1) {
            Segmented(loginMethods(region).map { it to tr(if (it == Method.Phone) "login.phone" else "login.email") }, method,
                enabled = !busy, modifier = Modifier.fillMaxWidth().padding(top = Tk.Sp.s6)) { method = it; clearInputs() }
        }
        Column(Modifier.padding(top = Tk.Sp.s4).bringIntoViewRequester(form), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            FormField(identity, { if (!busy) identity = it.trim() }, tr(if (method == Method.Phone) "login.phonePlaceholder" else "login.emailPlaceholder"),
                keyboardType = if (method == Method.Phone) KeyboardType.Phone else KeyboardType.Email, enabled = !busy,
                imeAction = ImeAction.Next, onFocus = { editing = true }, modifier = Modifier.focusRequester(focus))
            FormField(password, { if (!busy) password = it }, tr("login.passwordPlaceholder"), keyboardType = KeyboardType.Password,
                secret = true, enabled = !busy, imeAction = ImeAction.Done, onFocus = { editing = true })
            Row(Modifier.fillMaxWidth().heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm)).toggleable(agreementsAccepted, enabled = !busy, role = Role.Checkbox) { agreementsAccepted = it; if (it) error = null },
                verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = agreementsAccepted, onCheckedChange = null, enabled = !busy,
                    colors = CheckboxDefaults.colors(checkedColor = Tk.L.accent, uncheckedColor = Tk.L.fgFaint, checkmarkColor = Tk.L.onAccent))
                Spacer(Modifier.width(Tk.Sp.s2))
                FlowRow(verticalArrangement = Arrangement.Center, itemVerticalAlignment = Alignment.CenterVertically) {
                    Text(tr("login.consent"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(end = Tk.Sp.s1))
                    Text(tr("login.terms"), style = Fonts.body().copy(textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline), color = Tk.L.accentText,
                        modifier = Modifier.heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = !busy, role = Role.Button) { uriHandler.openUri(mobileTermsUrl(BuildConfig.FLAVOR)) }
                            .padding(horizontal = Tk.Sp.s1).wrapContentHeight(Alignment.CenterVertically))
                    Text(tr("privacy.policy"), style = Fonts.body().copy(textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline), color = Tk.L.accentText,
                        modifier = Modifier.heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = !busy, role = Role.Button) { uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR)) }
                            .padding(horizontal = Tk.Sp.s1).wrapContentHeight(Alignment.CenterVertically))
                }
            }
            maintained(error)?.let { StatusLine(it, error = true) }
            PrimaryButton(text = tr("login.title"), onClick = { keyboard?.hide(); signIn() }, busy = busy,
                enabled = identity.isNotBlank() && password.isNotEmpty() && agreementsAccepted, modifier = Modifier.padding(top = Tk.Sp.s1))
        }
        FlowRow(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2).offset(x = -Tk.Sp.s2), horizontalArrangement = Arrangement.SpaceBetween) {
            TextLinkButton(tr("login.register"), { openFlow("register") }, enabled = !busy)
            TextLinkButton(tr("login.forgotPassword"), { openFlow("reset") }, enabled = !busy)
        }
        Text(tr(if (region == AccountRegion.cn && method == Method.Email) "login.legacyEmailHint" else "login.webHint"),
            style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s2))
    }

    if (showLanguagePicker) com.aiworkdeck.mobile.features.settings.LanguageSheet(region, onDismiss = { showLanguagePicker = false })
}

/** 全大写、字距拉开的小标签——这套排版的签名。 */
@Composable
internal fun Eyebrow(text: String, modifier: Modifier = Modifier) {
    Text(text.uppercase(), style = Fonts.nano(), color = Tk.L.fgMuted, modifier = modifier)
}
