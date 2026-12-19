package com.aiworkdeck.mobile.features.settings

import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.model.PersonalName
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.foundation.clickable
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.contract.ContractCapabilities
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.auth.Eyebrow
import com.aiworkdeck.mobile.features.queue.TextAction
import com.aiworkdeck.mobile.features.queue.noRipple
import com.aiworkdeck.mobile.model.maskedPhone
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.EnvelopeKind
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.showsSubscriptionRow
import com.aiworkdeck.mobile.services.showsWxpayPro
import com.aiworkdeck.mobile.services.showsExternalRecharge
import com.aiworkdeck.mobile.services.showsPlayRecharge
import com.aiworkdeck.mobile.services.WxPayChannel
import com.aiworkdeck.mobile.services.wxpayAppEnabled
import com.aiworkdeck.mobile.services.BillingBalance
import com.aiworkdeck.mobile.services.MediaUsage
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.launch
import androidx.compose.material3.Icon
import androidx.compose.ui.res.painterResource
import com.aiworkdeck.mobile.R

/** 用量读不到时的占位。一条「—」比一行报错更符合这行信息的分量。 */
private const val DASH = "—"

private const val HELP_EMAIL = "hi@aiworkdeck.com"

/**
 * 本端的充值通道，唯一来源是 contract/capabilities.json。当前是 "external"：还没接通支付，
 * 入口只弹一句「去哪里充」。改回 "wxpay-app"（#428 真接通）时这里会跟着变，界面不会留错入口。
 */
private val RECHARGE_CHANNEL: String = ContractCapabilities.recharge

/**
 * 设置。账号名在顶；分组：费用、云端（用量与备份）、影像、通用（项目、语言、区域）、关于；末尾退出与注销。
 * 镜像 iOS `SettingsView`。
 */
@Composable
fun SettingsScreen(model: AppModel, onClose: () -> Unit, onOpen: (com.aiworkdeck.mobile.Overlay) -> Unit = {}) {
    val prefs = ServiceLocator.prefs
    val uriHandler = LocalUriHandler.current
    // 区域登录后固定（只在未登录的登录页能换），进页面读一次即可
    val region = remember { prefs.accountRegion }
    val project by model.selectedProject.collectAsStateWithLifecycle()
    val account by model.account.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()

    val organizationScope = remember { ServiceLocator.backend.personalAccountScope() }
    var organizeCaptures by remember { mutableStateOf(prefs.organizeCaptures(organizationScope)) }
    var saveToAlbum by remember { mutableStateOf(prefs.saveToAlbum) }
    var usage by remember { mutableStateOf<MediaUsage?>(null) }
    var balance by remember { mutableStateOf<BillingBalance?>(null) }
    var balanceErrorKey by remember { mutableStateOf<String?>(null) }
    // 未知态（还没拉完）默认就是「不渲染」，跟 NOT_CONNECTED/DISABLED/REVIEW_ACCOUNT 那三个终态
    // 共用同一副呈现——这三个本来就要整行不渲染，未知态借它们的默认值天然不会闪一下「—」
    // 再消失（dev-board#425 二轮复审 N6）。只有查到「该显示金额」或「该显示错误文案」两条路径
    // 才会把它翻成 false。
    var hideBalanceRow by remember { mutableStateOf(true) }
    // NOT_CONNECTED：余额行不渲染，但充值入口下面要补一句「充值后即开通」（dev-board#535）。
    var balanceNotConnected by remember { mutableStateOf(false) }
    var showRechargeNotice by remember { mutableStateOf(false) }
    // 微信 APP 支付（dev-board#428）：运行时开关见 wxpayAppEnabled；关着时入口行为与今天完全一样（只弹说明）
    var rechargeOpen by remember { mutableStateOf(false) }
    // Google Play 消耗型内购（dev-board#665）：仅 intl flavor + 国际区账号
    var playRechargeOpen by remember { mutableStateOf(false) }
    // Personal Pro with WeChat pay (POLISH M3): cn flavor + mainland account + contract flag
    var proOpen by remember { mutableStateOf(false) }
    var balanceKind by remember { mutableStateOf<EnvelopeKind?>(null) }
    // 充值确认到账后 +1：重拉余额、重建后付费段（欠款随之刷新）
    var billingReload by remember { mutableStateOf(0) }
    val canPlayRecharge = showsPlayRecharge(BuildConfig.FLAVOR, region) &&
        balance?.billingLine != "bqt" &&
        balanceKind != EnvelopeKind.DISABLED &&
        balanceKind != EnvelopeKind.REVIEW_ACCOUNT
    val openRecharge = {
        if (canPlayRecharge) {
            playRechargeOpen = true
        } else if (BuildConfig.FLAVOR != "intl") {
            // 余额没拉到时不知道是不是包晴天律师（只能在包晴天 App 充值），宁可只给说明也不放真实扣款入口
            if (balance != null && balance?.billingLine != "bqt" &&
                wxpayAppEnabled(BuildConfig.FLAVOR, region, BuildConfig.WXPAY_APP_ID, WxPayChannel.serverUnavailable, balanceKind)) {
                rechargeOpen = true
            } else {
                showRechargeNotice = true
            }
        }
    }
    var showLanguagePicker by remember { mutableStateOf(false) }
    var confirmingDelete by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var deleteError by remember { mutableStateOf<String?>(null) }
    var backupEnabled by remember { mutableStateOf<Boolean?>(null) }

    // 进页面拉一次用量。失败静默——占位「—」比一条报错更符合这行信息的分量。
    LaunchedEffect(Unit) { usage = try { model.mediaUsage() } catch (_: Exception) { null } }
    // 备份行右侧的「已开启 / 未开启」。读不到就不写状态，只留入口。
    LaunchedEffect(Unit) { backupEnabled = try { ServiceLocator.backend.backupConsent().enabled } catch (_: Exception) { null } }
    // 同上，余额读不到时不能拖垮整个设置页；两种业务失败态分别降级显示。
    LaunchedEffect(billingReload) {
        // 国际站计费未开通（dev-board#664）：不拉、不显示，hideBalanceRow 保持默认 true
        if (!region.showsBilling) return@LaunchedEffect
        try {
            balance = model.billingBalance()
            balanceKind = null
            hideBalanceRow = false
        } catch (e: ApiError) {
            val key = balanceFailureKey(e.kind)
            balanceKind = e.kind
            balanceNotConnected = e.kind == EnvelopeKind.NOT_CONNECTED
            if (key == null) {
                hideBalanceRow = true
            } else {
                balanceErrorKey = key
                hideBalanceRow = false
            }
        } catch (_: Exception) {
            balanceErrorKey = "balance.unavailable"
            hideBalanceRow = false
        }
    }

    LightStatusBar()
    WorkdeckTheme(dark = false) {
        Column(Modifier.fillMaxSize().background(Tk.L.bg).safeDrawingPadding().readableWidth()) {
            TopBar(onClose)

            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                    .padding(horizontal = Tk.Sp.gutter).padding(bottom = Tk.Sp.s16),
            ) {
                // 账号：名字放最上面，一眼知道登的是谁。
                Column(Modifier.padding(top = Tk.Sp.s4)) {
                    // 手机号注册的账号可能两个都空，或者是手机号 / 邮箱：都不当名字（dev-board#2256），至少告诉用户「已登录」
                    val name = account?.let { a ->
                        listOf(a.displayName, a.username).map(PersonalName::of).firstOrNull { it.isNotEmpty() } ?: tr("settings.signedIn")
                    } ?: tr("settings.signedIn")
                    Text(name, style = Fonts.heading(), color = Tk.L.fg)
                    // 手机号注册的账号 username 就是手机号：像小程序一样只露前三后四。
                    account?.username?.trim()?.takeIf { it.isNotEmpty() && it != name }?.let { Text(maskedPhone(it), style = Fonts.nano(), color = Tk.L.fgFaint) }
                }

                // 费用：余额、充值、订阅、后付费放一起；国际站计费未开通（dev-board#664）时整组不出现。
                if (region.showsBilling) {
                    Group(tr("settings.billing")) {
                        // 本期只展示余额：不放充值入口、不放任何指向官网充值的文案或链接
                        // （App Store 3.1.3 一旦出现站外购买行动号召就会触发强制内购）。
                        // NOT_CONNECTED/DISABLED/REVIEW_ACCOUNT 与「还没拉完」共用 hideBalanceRow
                        // 默认 true：这三个终态整行不渲染，不给任何误导性的补救指引；未知态借同一
                        // 默认值不闪烁（N6）。
                        val showRecharge = canPlayRecharge || (
                            balance?.billingLine != "bqt" && showsExternalRecharge(BuildConfig.FLAVOR, region, RECHARGE_CHANNEL)
                        )
                        if (!hideBalanceRow) {
                            // 充值紧跟在金额右边，像 iOS：一眼看到余额，顺手就能充。
                            InfoRow(tr("balance.title"), balanceCaption(balance, balanceErrorKey)) {
                                if (showRecharge) TextAction(tr("recharge.entry"), color = Tk.L.accentText, onClick = openRecharge)
                            }
                        } else if (showRecharge) {
                            TextAction(tr("recharge.entry"), color = Tk.L.accentText, onClick = openRecharge)
                        }
                        if (showRecharge && balanceNotConnected) {
                            Text(tr("recharge.openHint"), style = Fonts.nano(), color = Tk.L.fgFaint)
                        }
                        // 订阅状态与 iOS 同一行；安卓尚无商店内购通道，只读、不放购买入口（《上架和渠道》）。
                        if (balance != null && showsSubscriptionRow(BuildConfig.FLAVOR, balance?.subscription?.active == true)) {
                            val active = balance?.subscription?.active == true
                            val status = tr(if (active) "subscription.status.active" else "subscription.status.none")
                            if (!active && showsWxpayPro(BuildConfig.FLAVOR, region)) NavRow(tr("subscription.store.title"), status) { proOpen = true }
                            else InfoRow(tr("subscription.store.title"), status)
                        }
                        balance?.subscription?.takeIf { it.active }?.let { sub ->
                            InfoRow(tr("subscription.available"), creditsCaption(sub.availableCents))
                            InfoRow(tr("subscription.weekly"), "${creditsCaption(sub.weeklyUsedCents)} / ${creditsCaption(sub.weeklyLimitCents)}")
                            InfoRow(tr("subscription.monthly"), "${creditsCaption(sub.monthlyUsedCents)} / ${creditsCaption(sub.monthlyLimitCents)}")
                        }
                        // 安卓还没接通支付通道（微信开放平台 APP 支付未开通，dev-board#428），
                        // 契约 capabilities.recharge = "external"：入口照放，点开只说明去哪里充。
                        // **不跟着余额行显隐**——入口依赖新用户没有的状态正是 2026-09-09
                        // 「充值在哪」那起事故本身（contract/schema/billing.schema.json 的 UI 映射、
                        // docs/MOBILE_DEV_DISCIPLINE.md §1）。
                        // 包晴天律师只在包晴天 App 充值（本站充值会被服务端以 bqt_recharge_via_bqt 拒绝）：
                        // 收起充值与后付费段，只留一句去哪里充。
                        if (balance?.billingLine == "bqt") {
                            Text(tr("bqt.rechargeInBqt"), style = Fonts.small(), color = Tk.L.fgMuted)
                        } else {
                            androidx.compose.runtime.key(billingReload) {
                                PostpaidSection(canRepay = showRecharge, repay = openRecharge)
                            }
                        }
                    }
                }

                // 云端：用量与备份，都是「我的东西在云上占多少、有没有备份」。
                Group(tr("settings.cloud")) {
                    InfoRow(tr("settings.relay"), usageCaption(usage))
                    UsageBar(usage)
                    usage?.persistentUsedBytes?.let { used ->
                        val quota = usage?.persistentQuotaBytes
                        val caption = if (quota != null && usage?.persistentQuotaAvailable != false)
                            "${formatBytes(used)} / ${formatBytes(quota)}"
                        else tr("settings.quotaUnavailable", mapOf("used" to formatBytes(used)))
                        InfoRow(tr("settings.persistent"), caption)
                    }
                    NavRow(tr("backup.title"), backupEnabled?.let { tr(if (it) "backup.enabled" else "backup.disabled") }) {
                        onOpen(com.aiworkdeck.mobile.Overlay.Backup)
                    }
                    // 不计费区域也照旧渲染后付费段（它自己决定显示什么），参数不变。
                    if (!region.showsBilling) {
                        PostpaidSection(canRepay = showsExternalRecharge(BuildConfig.FLAVOR, region, RECHARGE_CHANNEL), repay = openRecharge)
                    }
                }

                // Firm review: a lawyer joins the firm's portal here; the Reviews tab appears once approved (iOS SettingsView).
                if (BuildConfig.FIRM_REVIEW) {
                    val firm = com.aiworkdeck.mobile.services.ServiceLocator.firm
                    val firmLinks by firm.overview.collectAsState(initial = emptyList())
                    LaunchedEffect(Unit) { if (firm.scope == null) firm.restore() }
                    val value = com.aiworkdeck.mobile.services.firm.FirmStatus.settings(firmLinks.map { (l, s) -> s.access to (s.me?.firm?.text?.takeIf { it.isNotEmpty() } ?: l.portalID) })
                    Group(tr("firm.settings.title")) {
                        NavRow(tr("firm.settings.title"), when (value) {
                            is com.aiworkdeck.mobile.services.firm.FirmStatus.SettingsValue.Text -> value.text
                            is com.aiworkdeck.mobile.services.firm.FirmStatus.SettingsValue.Key -> tr(value.key, value.vars)
                            null -> null
                        }) { onOpen(com.aiworkdeck.mobile.Overlay.Firm) }
                    }
                }

                Group(tr("settings.media")) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                        Column(Modifier.weight(1f)) {
                            Text(tr("organize.title"), style = Fonts.body(), color = Tk.L.fg)
                            Text(tr("organize.hint"), style = Fonts.nano(), color = Tk.L.fgFaint)
                        }
                        Switch(checked = organizeCaptures, onCheckedChange = {
                            if (organizationScope == ServiceLocator.backend.personalAccountScope()) {
                                prefs.setOrganizeCaptures(organizationScope, it); organizeCaptures = it
                            }
                        }, colors = SwitchDefaults.colors(checkedTrackColor = Tk.L.accent))
                    }

                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(tr("settings.saveToAlbum"), style = Fonts.body(), color = Tk.L.fg)
                            // 把权衡摆在这儿，让每次选择都是知情的：尽调影像进相册，
                            // 手机丢了或被查时它就躺在那儿。
                            Text(tr("settings.saveToAlbum.hint"), style = Fonts.nano(), color = Tk.L.fgFaint)
                        }
                        Switch(
                            checked = saveToAlbum,
                            onCheckedChange = { saveToAlbum = it; prefs.saveToAlbum = it },
                            colors = SwitchDefaults.colors(checkedTrackColor = Tk.L.accent),
                        )
                    }
                    // Local originals are not a switch but a note (iOS SettingsView): a footnote, not another toggle.
                    Text(tr("settings.originals") + " · " + tr("settings.originals.hint"), style = Fonts.nano(), color = Tk.L.fgFaint)
                }

                Group(tr("settings.general")) {
                    NavRow(tr("settings.switchProject"), project?.name ?: DASH) {
                        onOpen(com.aiworkdeck.mobile.Overlay.Projects)
                    }
                    NavRow(tr("settings.language"), L10n.currentDisplayName) { showLanguagePicker = true }
                    // 区域登录后固定，这里只读；换区要退出登录后在登录页重选。
                    InfoRow(tr("settings.region"), tr(region.labelKey))
                }

                Group(tr("settings.about")) {
                    InfoRow(tr("settings.version"), BuildConfig.VERSION_NAME)
                    InfoRow(tr("settings.package"), BuildConfig.APPLICATION_ID)
                    NavRow(tr("settings.help"), HELP_EMAIL) { uriHandler.openUri("mailto:$HELP_EMAIL") }
                    InfoRow(tr("settings.server"), Uri.parse(com.aiworkdeck.mobile.services.DebugAccountBase.base ?: region.baseUrl).host ?: DASH)
                    TextAction(tr("privacy.policy"), color = Tk.L.accentText) {
                        uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR))
                    }
                    if (BuildConfig.FLAVOR == "cn") {
                        TextAction(ContractCapabilities.androidAppFiling, color = Tk.L.accentText) {
                            uriHandler.openUri("https://beian.miit.gov.cn/")
                        }
                    }
                }

                TextAction(tr("common.signOut"), color = Tk.S.failedText, modifier = Modifier.padding(top = Tk.Sp.s4)) { model.signOut(); onClose() }
                // 各应用商店的账号删除要求（与 App Store 5.1.1(v)）都指向这个入口。
                // 放在退出登录下面、字号更小：它比退出重得多，不该长得一样容易误点。
                Text(
                    tr("settings.deleteAccount"), style = Fonts.micro(), color = Tk.L.fgMuted,
                    modifier = Modifier.heightIn(min = Tk.touchMin).noRipple { confirmingDelete = true }
                        .wrapContentHeight(),
                )
            }
        }

        if (rechargeOpen) {
            RechargeScreen(
                onClose = { paid -> rechargeOpen = false; if (paid) billingReload++ },
                onChannelUnavailable = { WxPayChannel.serverUnavailable = true; rechargeOpen = false; showRechargeNotice = true },
            )
        }

        if (proOpen) {
            ProScreen(onClose = { paid -> proOpen = false; if (paid) billingReload++ })
        }

        if (playRechargeOpen) {
            PlayRechargeScreen(
                onClose = { playRechargeOpen = false; billingReload++ },
            )
        }

        // 本端还不能充值时的说明。只有一个「知道了」：这不是一个待办，是一句去哪儿充的指路。
        if (showRechargeNotice) {
            AlertDialog(
                onDismissRequest = { showRechargeNotice = false },
                title = { Text(tr("recharge.external.title")) },
                text = { Text(tr("recharge.external.body")) },
                confirmButton = {
                    TextButton(onClick = { showRechargeNotice = false }) { Text(tr("common.close")) }
                },
            )
        }

        if (showLanguagePicker) {
            AlertDialog(
                onDismissRequest = { showLanguagePicker = false },
                title = { Text(tr("settings.language")) },
                text = {
                    Column(Modifier.verticalScroll(rememberScrollState())) {
                        val options = listOf(L10n.SYSTEM_PREFERENCE to tr("settings.languageFollowSystem")) +
                            L10n.supportedLocales.map { it.code to it.nativeName }
                        for ((code, label) in options) {
                            val selected = L10n.preference == code
                            Text(
                                text = label,
                                style = Fonts.body(),
                                color = if (selected) Tk.L.accentText else Tk.L.fg,
                                modifier = Modifier.fillMaxWidth().heightIn(min = Tk.touchMin)
                                    .noRipple {
                                        prefs.appLocale = code
                                        L10n.applyPreference(code, region)
                                        showLanguagePicker = false
                                    }
                                    .wrapContentHeight(),
                            )
                        }
                    }
                },
                confirmButton = {
                    TextButton(onClick = { showLanguagePicker = false }) { Text(tr("common.close")) }
                },
            )
        }

        // 注销进行中：整屏遮住，免得在等服务端时又点了别的（与 iOS 同）
        if (deleting) Box(Modifier.fillMaxSize().background(Tk.L.bg.copy(alpha = 0.92f)).clickable(enabled = true, onClick = {}), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                CircularProgressIndicator(color = Tk.L.accentText)
                Text(tr("settings.deleteAccount.deleting"), style = Fonts.body(), color = Tk.L.fg)
            }
        }
        deleteError?.let { message ->
            AlertDialog(onDismissRequest = { deleteError = null }, title = { Text(tr("settings.deleteAccount.failed")) }, text = { Text(message) },
                confirmButton = { TextButton(onClick = { deleteError = null }) { Text(tr("common.ok")) } })
        }
        // 不可逆，所以走二次确认；文案把「删什么、不删什么」都说全——
        // 只写「无法恢复」等于没说清代价。
        if (confirmingDelete) {
            AlertDialog(
                onDismissRequest = { if (!deleting) confirmingDelete = false },
                title = { Text(tr("settings.deleteAccount.title")) },
                text = { Text(tr("settings.deleteAccount.confirm")) },
                confirmButton = {
                    TextButton(
                        enabled = !deleting,
                        onClick = {
                            deleting = true
                            scope.launch {
                                try {
                                    confirmingDelete = false
                                    model.deleteAccount()
                                    onClose()
                                } catch (e: Exception) {
                                    confirmingDelete = false
                                    deleteError = userFacingMessage(e)
                                }
                                deleting = false
                            }
                        },
                    ) { Text(tr("settings.deleteAccount"), color = Tk.S.failedText) }
                },
                dismissButton = {
                    TextButton(enabled = !deleting, onClick = { confirmingDelete = false }) {
                        Text(tr("common.cancel"))
                    }
                },
            )
        }
    }
}

/** 「已用 / 配额」。满了之后上传会被拒并提示去桌面端收件，这行让用户提前有数。 */
private fun creditsCaption(cents: Long): String = tr("subscription.credits",
    mapOf("amount" to String.format(java.util.Locale.ROOT, "%.2f", cents / 100.0)))

private fun usageCaption(usage: MediaUsage?): String {
    val u = usage ?: return DASH
    return tr("settings.usage", mapOf("used" to formatBytes(u.usedBytes), "quota" to formatBytes(u.quotaBytes)))
}

/**
 * 余额行文案：拿到值就格式化金额（币种符号跟响应里的 currency 走，不写死 ¥）；
 * 读不到就按 [balanceFailureKey] 分类好的错误键降级（本期只会是 balance.unavailable——
 * NOT_CONNECTED/DISABLED/REVIEW_ACCOUNT 与「还没拉完」都由调用方整行不渲染，走不到这个
 * 函数；DASH 分支因此在当前调用点不可达，留着只为防御式兜底）。
 */
private fun balanceCaption(balance: BillingBalance?, errorKey: String?): String {
    balance?.let { return tr("balance.amount", mapOf("amount" to formatMoney(it.balanceCents, it.currency))) }
    return errorKey?.let { tr(it) } ?: DASH
}

/** 细条。配额本身不是状态，所以用中性的强调色而不是状态点那三色。 */
@Composable
private fun UsageBar(usage: MediaUsage?) {
    val fraction = usage?.takeIf { it.quotaBytes > 0 }
        ?.let { (it.usedBytes.toDouble() / it.quotaBytes).coerceIn(0.0, 1.0).toFloat() } ?: 0f
    Box(Modifier.fillMaxWidth().height(2.dp).background(Tk.L.sunken)) {
        if (fraction > 0f) {
            Box(Modifier.fillMaxWidth(fraction).height(2.dp).background(Tk.L.accentText))
        }
    }
}

@Composable
private fun TopBar(onClose: () -> Unit) {
    Column {
        Row(
            Modifier.fillMaxWidth().padding(start = Tk.Sp.s2, end = Tk.Sp.gutter, bottom = Tk.Sp.s2),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
        ) {
            Box(
                Modifier.size(Tk.touchMin).noRipple(onClose)
                    .semantics { contentDescription = tr("common.close") },
                contentAlignment = Alignment.Center,
            ) { Text("✕", style = Fonts.body(), color = Tk.L.fg) }
            Text(tr("home.settings"), style = Fonts.heading(), color = Tk.L.fg)
        }
        Hairline(color = Tk.L.rule)
    }
}

@Composable
private fun Group(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
        Eyebrow(title, Modifier.padding(top = Tk.Sp.s6, bottom = Tk.Sp.s1))
        content()
        Hairline(color = Tk.L.rule, modifier = Modifier.padding(top = Tk.Sp.s2))
    }
}

/** 一行一项：名称在左，值在右，单行。 */
@Composable
private fun InfoRow(key: String, value: String, valueColor: Color = Tk.L.fgMuted, trailing: (@Composable () -> Unit)? = null) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 32.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        Text(key, style = Fonts.small(), color = Tk.L.fg, maxLines = 1)
        Text(
            value, style = Fonts.small(), color = valueColor, maxLines = 1, overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.End, modifier = Modifier.weight(1f),
        )
        trailing?.invoke()
    }
}

/** 可点的一行：名称、可选值、右箭头。 */
@Composable
private fun NavRow(title: String, value: String?, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = Tk.touchMin).noRipple(onClick),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        Text(title, style = Fonts.small(), color = Tk.L.fg, maxLines = 1)
        Text(
            value.orEmpty(), style = Fonts.small(), color = Tk.L.fgMuted, maxLines = 1, overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.End, modifier = Modifier.weight(1f),
        )
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = Tk.L.fgFaint, modifier = Modifier.size(20.dp))
    }
}
