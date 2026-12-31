package com.aiworkdeck.mobile.features.settings

import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.model.PersonalName
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.windowInsetsBottomHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.foundation.clickable
import androidx.compose.material3.Text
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.contract.ContractBrand
import com.aiworkdeck.contract.ContractCapabilities
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.design.Fonts
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import com.aiworkdeck.mobile.design.Avatar
import com.aiworkdeck.mobile.services.RecordingState
import com.aiworkdeck.mobile.design.ConfirmDialog
import com.aiworkdeck.mobile.design.KitSheet
import androidx.compose.foundation.layout.size
import com.aiworkdeck.mobile.design.DestructiveRow
import com.aiworkdeck.mobile.design.GroupedSection
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.ToggleRow
import com.aiworkdeck.mobile.design.UsageBar
import com.aiworkdeck.mobile.design.ValueRow
import com.aiworkdeck.mobile.design.usageFraction
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.maintenanceNow
import com.aiworkdeck.mobile.design.maintenanceOr
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.maskedPhone
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.EnvelopeKind
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.showsSubscriptionRow
import com.aiworkdeck.mobile.services.showsWxpayPro
import com.aiworkdeck.mobile.services.rechargeNoticeKeys
import com.aiworkdeck.mobile.services.showsExternalRecharge
import com.aiworkdeck.mobile.services.showsPlayRecharge
import com.aiworkdeck.mobile.services.WxPayChannel
import com.aiworkdeck.mobile.services.wxpayAppEnabled
import com.aiworkdeck.mobile.services.BillingBalance
import com.aiworkdeck.mobile.services.PostpaidEntry
import com.aiworkdeck.mobile.services.postpaidEntry
import com.aiworkdeck.mobile.services.MaintenanceException
import com.aiworkdeck.mobile.services.MediaUsage
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.launch

/** 用量读不到时的占位。一条「—」比一行报错更符合这行信息的分量。 */
private const val DASH = "—"

private const val HELP_EMAIL = ContractBrand.supportEmail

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
    fun storeOrganize(on: Boolean) {
        if (organizationScope == ServiceLocator.backend.personalAccountScope()) { prefs.setOrganizeCaptures(organizationScope, on); organizeCaptures = on }
    }
    var cloudConsent by remember { mutableStateOf<com.aiworkdeck.mobile.services.CloudConsent?>(null) }
    var cloudQuestion by remember { mutableStateOf<CloudConsentQuestion?>(null) }
    var organizeAfterConsent by remember { mutableStateOf(false) }
    var cloudConsentFailed by remember { mutableStateOf<String?>(null) }
    var cloudConsentReload by remember { mutableStateOf(0) }
    // What the page reads it reads again once maintenance is over.
    val down = maintenanceNow()
    val up = down == null
    LaunchedEffect(cloudConsentReload, up) {
        if (!up) return@LaunchedEffect
        if (com.aiworkdeck.mobile.ScreenshotMode.demo) return@LaunchedEffect
        val consent = try { ServiceLocator.backend.cloudConsent() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { return@LaunchedEffect }
        cloudConsent = consent
        // Said no on the computer or in Word: the switch here goes off too.
        if (consent.state == "blocked") storeOrganize(false)
    }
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
    var showRechargeNotice by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "notice") }
    // 微信 APP 支付（dev-board#428）：运行时开关见 wxpayAppEnabled；关着时入口行为与今天完全一样（只弹说明）
    var rechargeOpen by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "recharge") }
    // Google Play 消耗型内购（dev-board#665）：仅 intl flavor + 国际区账号
    var playRechargeOpen by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "play") }
    // Personal Pro with WeChat pay (POLISH M3): cn flavor + mainland account + contract flag
    var proOpen by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "pro") }
    var balanceKind by remember { mutableStateOf<EnvelopeKind?>(null) }
    // 充值确认到账后 +1：重拉余额、重建后付费段（欠款随之刷新）
    var billingReload by remember { mutableStateOf(0) }
    val bqt = postpaidEntry(balance) == PostpaidEntry.bqt
    val canPlayRecharge = showsPlayRecharge(BuildConfig.FLAVOR, region) &&
        !bqt &&
        balanceKind != EnvelopeKind.DISABLED &&
        balanceKind != EnvelopeKind.REVIEW_ACCOUNT
    val openRecharge = {
        if (canPlayRecharge) {
            playRechargeOpen = true
        } else if (BuildConfig.FLAVOR != "intl") {
            // 余额没拉到时不知道是不是包晴天律师（只能在包晴天 App 充值），宁可只给说明也不放真实扣款入口
            if (balance != null && !bqt &&
                wxpayAppEnabled(BuildConfig.FLAVOR, region, BuildConfig.WXPAY_APP_ID, WxPayChannel.serverUnavailable, balanceKind)) {
                rechargeOpen = true
            } else {
                showRechargeNotice = true
            }
        }
    }
    var showLanguagePicker by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "language") }
    var showDiagnostics by remember { mutableStateOf(false) }
    var copying by remember { mutableStateOf(false) }
    /** A copy was made or tried: the question then says what is still missing. */
    var copyTried by remember { mutableStateOf(false) }
    var confirmingDelete by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "delete") }
    var recordingFirst by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var deleteError by remember { mutableStateOf<String?>(null) }
    var backupEnabled by remember { mutableStateOf<Boolean?>(null) }

    // 进页面拉一次用量。失败静默——占位「—」比一条报错更符合这行信息的分量。
    LaunchedEffect(up) { if (up) usage = try { model.mediaUsage() } catch (_: Exception) { usage } }
    // 备份行右侧的「已开启 / 未开启」。读不到就不写状态，只留入口。
    LaunchedEffect(up) { if (up) backupEnabled = if (com.aiworkdeck.mobile.ScreenshotMode.demo) true else try { ServiceLocator.backend.backupConsent().enabled } catch (_: Exception) { backupEnabled } }
    // 同上，余额读不到时不能拖垮整个设置页；两种业务失败态分别降级显示。
    LaunchedEffect(billingReload, up) {
        if (!up) return@LaunchedEffect
        // 国际站计费未开通（dev-board#664）：不拉、不显示，hideBalanceRow 保持默认 true
        if (!region.showsBilling(BuildConfig.FLAVOR)) return@LaunchedEffect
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
        } catch (_: MaintenanceException) {   // the line under the name says it
        } catch (_: Exception) {
            balanceErrorKey = "balance.unavailable"
            hideBalanceRow = false
        }
    }

    LightStatusBar()
    // The sheet asks the server who is signed in each time it opens (a restored session starts without a name).
    LaunchedEffect(Unit) { model.refreshAccount() }
    WorkdeckTheme(dark = false) {
        val scroll = rememberScrollState()
        val scrolled = scroll.value > 0
        val night = com.aiworkdeck.mobile.design.LocalNightPaper.current
        val scrolledBg = if (night) Tk.D.surface2 else Tk.L.page
        val scrolledRule = if (night) Tk.D.fgFaint.copy(alpha = 0.45f) else Tk.L.ruleStrong
        val topBarBg by androidx.compose.animation.animateColorAsState(
            if (scrolled) scrolledBg else Tk.L.groupedPage,
            androidx.compose.animation.core.tween(com.aiworkdeck.mobile.design.Motion.fastMs),
            label = "settings-topbar-bg",
        )
        Column(Modifier.fillMaxSize().background(Tk.L.groupedPage)) {
            Surface(
                color = topBarBg,
                shadowElevation = if (scrolled) 3.dp else 0.dp,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.fillMaxWidth().statusBarsPadding()) {
                    SheetTopBar(tr("home.settings"), onClose, modifier = Modifier.readableWidth(), closeTag = "settings.close")
                    if (scrolled) com.aiworkdeck.mobile.design.Hairline(color = scrolledRule)
                }
            }

            Column(
                Modifier.weight(1f).fillMaxWidth().verticalScroll(scroll).readableWidth()
                    .padding(horizontal = Tk.Sp.s4).padding(bottom = Tk.Sp.s8),
            ) {
                AccountHeader(account)
                down?.let { StatusLine(it, actions = listOf(tr("project.retry") to { model.probeMaintenance() }), modifier = Modifier.padding(start = Tk.Sp.s4, top = Tk.Sp.s2)) }

                // 本期只展示余额：不放任何指向官网充值的文案或链接（App Store 3.1.3）。NOT_CONNECTED/DISABLED/REVIEW_ACCOUNT
                // 与「还没拉完」共用 hideBalanceRow 默认 true：金额不渲染（N6 不闪）。充值入口不跟着余额行显隐
                // （2026-09-09「充值在哪」事故，contract/schema/billing.schema.json 的 UI 映射）。
                // 国际站计费未开通（dev-board#664）时整组不出现。
                if (region.showsBilling(BuildConfig.FLAVOR)) {
                    val showRecharge = canPlayRecharge || (
                        !bqt && showsExternalRecharge(BuildConfig.FLAVOR, region, RECHARGE_CHANNEL)
                    )
                    val amount = balance?.takeIf { !hideBalanceRow }?.let { balanceCaption(it, null) }
                    val failure = balanceErrorKey?.takeIf { !hideBalanceRow && balance == null }?.let { tr(it) }
                        ?: tr("recharge.openHint").takeIf { showRecharge && balanceNotConnected }
                    val sub = balance?.subscription?.takeIf { it.active && region.site.plan }
                    val currency = balance?.currency.orEmpty()
                    // 包晴天律师只在包晴天 App 充值：收起充值与后付费段，只留一句去哪里充。
                    GroupedSection {
                        if (!hideBalanceRow || showRecharge) row {
                            BalanceBlock(amount, failure, if (showRecharge) openRecharge else null)
                        }
                        if (bqt) row { Text(tr("bqt.rechargeInBqt"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(Tk.Sp.s4)) }
                        sub?.let { sb ->
                            row { ValueRow(tr("subscription.available"), formatMoney(sb.availableCents, currency)) }
                            row {
                                Column {
                                    if (hasWeeklyLimit(sb.monthlyLimitCents, sb.weeklyLimitCents)) {
                                        UsageBar(tr("subscription.weekly"), subscriptionUsage(sb.weeklyUsedCents, sb.weeklyLimitCents, currency),
                                            usageFraction(sb.weeklyUsedCents, sb.weeklyLimitCents))
                                    }
                                    UsageBar(tr("subscription.monthly"), subscriptionUsage(sb.monthlyUsedCents, sb.monthlyLimitCents, currency),
                                        usageFraction(sb.monthlyUsedCents, sb.monthlyLimitCents))
                                }
                            }
                        }
                    }
                    GroupedSection {
                        // 订阅状态；安卓尚无商店内购通道，只读、不放购买入口（《上架和渠道》），微信 Pro 除外。
                        if (balance != null && showsSubscriptionRow(BuildConfig.FLAVOR, sub != null)) row {
                            val active = balance?.subscription?.active == true
                            val status = tr(if (active) "subscription.status.active" else "subscription.status.none")
                            if (!active && showsWxpayPro(BuildConfig.FLAVOR, region)) ValueRow(tr("subscription.store.title"), status, onClick = { proOpen = true })
                            else ValueRow(tr("subscription.store.title"), status)
                        }
                        if (!bqt && region.showsPostpaid(BuildConfig.FLAVOR)) row {
                            androidx.compose.runtime.key(billingReload) {
                                PostpaidSection(canRepay = showRecharge, repay = openRecharge)
                            }
                        }
                    }
                }

                // 云端：用量与备份，都是「我的东西在云上占多少、有没有备份」。
                GroupedSection(label = tr("settings.cloud")) {
                    row {
                        Column {
                            UsageBar(tr("settings.relay"), usageCaption(usage), usage?.let { usageFraction(it.usedBytes, it.quotaBytes) })
                            usage?.persistentUsedBytes?.let { used ->
                                val quota = usage?.persistentQuotaBytes
                                val available = quota != null && usage?.persistentQuotaAvailable != false
                                val caption = if (available) "${formatBytes(used)} / ${formatBytes(quota!!)}"
                                else tr("settings.quotaUnavailable", mapOf("used" to formatBytes(used)))
                                UsageBar(tr("settings.persistent"), caption, if (available) usageFraction(used, quota) else null)
                            }
                        }
                    }
                    row {
                        ValueRow(tr("backup.title"), backupEnabled?.let { tr(if (it) "backup.enabled" else "backup.disabled") },
                            onClick = { onOpen(com.aiworkdeck.mobile.Overlay.Backup) })
                    }
                }

                // Firm review: a lawyer joins the firm's portal here; the Reviews tab appears once approved (iOS SettingsView).
                if (BuildConfig.FIRM_REVIEW && ContractBrand.firmPortals.isNotEmpty()) {
                    val firm = com.aiworkdeck.mobile.services.ServiceLocator.firm
                    val firmLinks by firm.overview.collectAsState(initial = emptyList())
                    LaunchedEffect(Unit) { if (firm.scope == null) firm.restore() }
                    val value = com.aiworkdeck.mobile.services.firm.FirmStatus.settings(firmLinks.map { (l, s) -> s.access to (s.me?.firm?.text?.takeIf { it.isNotEmpty() } ?: l.portalID) })
                    GroupedSection(label = tr("firm.tab")) {
                        row {
                            ValueRow(tr("firm.settings.title"), when (value) {
                                is com.aiworkdeck.mobile.services.firm.FirmStatus.SettingsValue.Text -> value.text
                                is com.aiworkdeck.mobile.services.firm.FirmStatus.SettingsValue.Key -> tr(value.key, value.vars)
                                null -> null
                            }, onClick = { onOpen(com.aiworkdeck.mobile.Overlay.Firm) }, modifier = Modifier.testTag("settings.firm"))
                        }
                    }
                }

                // Local originals are not a switch but a note (iOS SettingsView): the group's footnote.
                GroupedSection(label = tr("settings.media"), footnote = tr("settings.originals") + " · " + tr("settings.originals.hint")) {
                    row {
                        ToggleRow(tr("organize.title"), tr("organize.hint"), organizeCaptures, onChange = { on ->
                            if (!on) storeOrganize(false)
                            // Switching on needs the separate consent first (dev-board#2650); the switch stays off until it is given.
                            else scope.launch {
                                try {
                                    val consent = ServiceLocator.backend.cloudConsent()
                                    if (consent.state == "ok") storeOrganize(true) else {
                                        organizeAfterConsent = true
                                        cloudQuestion = if (consent.state == "blocked") CloudConsentQuestion.AfterNo else CloudConsentQuestion.First
                                    }
                                } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { cloudConsentFailed = maintenanceOr(e, "cloudConsent.failed") }
                            }
                        })
                    }
                    cloudConsent?.answer?.takeIf { it.isNotEmpty() }?.let { answer ->
                        row { ValueRow(tr("cloudConsent.setting"), tr("cloudConsent.$answer"), onClick = {
                            cloudQuestion = if (answer == "yes") CloudConsentQuestion.Agreed else CloudConsentQuestion.AfterNo
                        }, modifier = Modifier.testTag("settings.cloudConsent")) }
                    }
                    // 把权衡摆在这儿，让每次选择都是知情的：尽调影像进相册，手机丢了或被查时它就躺在那儿。
                    row { ToggleRow(tr("settings.saveToAlbum"), tr("settings.saveToAlbum.hint"), saveToAlbum, onChange = { saveToAlbum = it; prefs.saveToAlbum = it }) }
                }

                GroupedSection(label = tr("settings.general")) {
                    row { ValueRow(tr("settings.switchProject"), project?.name ?: DASH, onClick = { onOpen(com.aiworkdeck.mobile.Overlay.Projects) }) }
                    row { ValueRow(tr("settings.language"), L10n.currentDisplayName, onClick = { showLanguagePicker = true }) }
                    // 区域登录后固定，这里只读；换区要退出登录后在登录页重选。
                    row { ValueRow(tr("settings.region"), tr(region.labelKey)) }
                }

                GroupedSection(label = tr("settings.about")) {
                    row { ValueRow(tr("settings.version"), BuildConfig.VERSION_NAME, onClick = { showDiagnostics = true }, chevron = false) }
                    row { ValueRow(tr("settings.help"), HELP_EMAIL, onClick = { uriHandler.openUri("mailto:$HELP_EMAIL") }, valueColor = Tk.L.accentText, chevron = false) }
                    row { ValueRow(tr("privacy.policy"), onClick = { uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR)) }) }
                    if (BuildConfig.FLAVOR == "cn" && ContractBrand.appFiling.isNotEmpty()) row {
                        ValueRow(ContractBrand.appFiling, onClick = { uriHandler.openUri("https://beian.miit.gov.cn/") })
                    }
                }

                GroupedSection {
                    row { DestructiveRow(tr("common.signOut"), onClick = { RecordingState.leaveAccount({ recordingFirst = true }) { model.signOut(); onClose() } }) }
                }
                // 各应用商店的账号删除要求（与 App Store 5.1.1(v)）都指向这个入口。
                // 放在退出登录下面、字号更小：它比退出重得多，不该长得一样容易误点。
                TextLinkButton(tr("settings.deleteAccount"), { RecordingState.leaveAccount({ recordingFirst = true }) { copyTried = false; scope.launch { model.refresh(); confirmingDelete = true } } }, color = Tk.L.fgMuted, small = true,
                    modifier = Modifier.align(Alignment.CenterHorizontally).padding(top = Tk.Sp.s3))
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

        com.aiworkdeck.mobile.design.OverlayHost(playRechargeOpen) {
            PlayRechargeScreen(
                onClose = { playRechargeOpen = false; billingReload++ },
            )
        }

        // 本端还不能充值时的说明：一句去哪儿充的指路，不是待办。A sheet, not an alert (spec 5, AC7).
        if (showRechargeNotice) {
            val (title, text) = rechargeNoticeKeys()
            KitSheet(tr(title), onDismiss = { showRechargeNotice = false }) {
                Text(tr(text), style = Fonts.lead(), color = Tk.L.fg,
                    modifier = Modifier.padding(start = Tk.Sp.s5, end = Tk.Sp.s5, top = Tk.Sp.s2, bottom = Tk.Sp.s8))
            }
        }

        if (showLanguagePicker) LanguageSheet(region, onDismiss = { showLanguagePicker = false })

        if (showDiagnostics) {
            KitSheet(tr("settings.about"), onDismiss = { showDiagnostics = false }) {
                Column(Modifier.padding(horizontal = Tk.Sp.s4).padding(bottom = Tk.Sp.s8)) {
                    GroupedSection {
                        row { ValueRow(tr("settings.version"), BuildConfig.VERSION_NAME) }
                        row { ValueRow(tr("settings.package"), BuildConfig.APPLICATION_ID) }
                        row { ValueRow(tr("settings.server"), Uri.parse(com.aiworkdeck.mobile.services.DebugAccountBase.base ?: region.baseUrl).host ?: DASH) }
                    }
                }
            }
        }

        // 注销进行中：整屏遮住，免得在等服务端时又点了别的（与 iOS 同）
        if (deleting || copying) Box(Modifier.fillMaxSize().background(Tk.L.groupedPage.copy(alpha = 0.94f)).clickable(enabled = true, onClick = {}), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                CircularProgressIndicator(color = Tk.L.accentText, strokeWidth = 2.dp, modifier = Modifier.size(28.dp))
                Text(tr(if (deleting) "settings.deleteAccount.deleting" else "settings.deleteAccount.saving"), style = Fonts.body(), color = Tk.L.fg)
            }
        }
        cloudQuestion?.let { question ->
            CloudConsentDialog(question, onAnswered = { agreed ->
                // Agreeing here answers the question the switch asked; from the row it only changes the answer.
                if (agreed && organizeAfterConsent) storeOrganize(true)
                if (!agreed) organizeCaptures = false
                cloudQuestion = null; organizeAfterConsent = false; cloudConsentReload++
            }, onDismiss = { cloudQuestion = null; organizeAfterConsent = false })
        }
        maintained(cloudConsentFailed)?.let { ConfirmDialog(tr("cloudConsent.setting"), it, confirm = tr("common.ok"),
            onConfirm = { cloudConsentFailed = null }, onDismiss = { cloudConsentFailed = null }, dismiss = null) }
        if (recordingFirst) ConfirmDialog(tr("settings.stopRecordingFirst"), null, confirm = tr("common.ok"),
            onConfirm = { recordingFirst = false }, onDismiss = { recordingFirst = false }, dismiss = null)
        maintained(deleteError)?.let { message ->
            ConfirmDialog(tr("settings.deleteAccount.failed"), message, confirm = tr("common.ok"), onConfirm = { deleteError = null },
                onDismiss = { deleteError = null }, dismiss = null)
        }
        // 不可逆，所以走二次确认；文案把「删什么、不删什么」都说全——只写「无法恢复」等于没说清代价。
        if (confirmingDelete) {
            val left = model.uncopied().size
            val hidden = model.hiddenCaptures.value
            val message = when {
                copyTried && left == 0 -> tr("settings.deleteAccount.saved")
                copyTried -> tr("settings.deleteAccount.saveLeft", mapOf("n" to left))
                else -> listOfNotNull(tr("settings.deleteAccount.confirm"),
                    if (left > 0) tr("settings.deleteAccount.saveHint", mapOf("n" to left)) else null,
                    if (hidden.unrecorded.isNotEmpty()) tr("library.hiddenUnrecorded", mapOf("n" to hidden.unrecorded.size)) else null,
                    if (hidden.verifying > 0) tr("library.hiddenVerifying", mapOf("n" to hidden.verifying)) else null).joinToString("\n\n")
            }
            ConfirmDialog(tr("settings.deleteAccount.title"), message, confirm = tr("settings.deleteAccount"),
                extra = if (left == 0) null else tr(if (copyTried) "settings.deleteAccount.saveAgain" else "settings.deleteAccount.save"),
                // Saves, then asks again. Never goes on to delete by itself.
                onExtra = {
                    confirmingDelete = false; copying = true
                    scope.launch { model.saveCopies(); copying = false; copyTried = true; confirmingDelete = true }
                },
                destructive = true, enabled = !deleting, onDismiss = { if (!deleting) confirmingDelete = false },
                onConfirm = {
                    RecordingState.leaveAccount({ confirmingDelete = false; recordingFirst = true }) {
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
                    }
                })
        }
    }
}

/** 国际站 Pro 没有每周上限，官网把周上限写成与每 30 天相同：不显示「每周」那一行（dev-board#2991）。 */
internal fun hasWeeklyLimit(monthlyCents: Long, weeklyCents: Long): Boolean =
    weeklyCents > 0 && (monthlyCents <= 0 || weeklyCents < monthlyCents)

/** Used / limit of a subscription period, as money in the balance's currency: "¥186.00 / ¥200.00". */
internal fun subscriptionUsage(usedCents: Long, limitCents: Long, currency: String): String =
    "${formatMoney(usedCents, currency)} / ${formatMoney(limitCents, currency)}"

/** 「已用 / 配额」。满了之后上传会被拒并提示去桌面端收件，这行让用户提前有数。 */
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

/**
 * Header (spec 4, A1): the avatar (64) centred, the name (title) 12 below, the masked phone or email (body, fgMuted)
 * 2 below. Without a personal name the masked phone or email is the title line. "Signed in" is no longer shown.
 */
@Composable
private fun AccountHeader(account: com.aiworkdeck.mobile.services.AccountUser?) {
    val name = account?.let { a -> listOf(a.displayName, a.username).map(PersonalName::of).firstOrNull { it.isNotEmpty() } }
    val contact = account?.username?.trim()?.takeIf { it.isNotEmpty() && it != name }?.let(::maskedPhone)
    val first = name ?: contact
    val second = contact.takeIf { name != null }
    Column(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2), horizontalAlignment = Alignment.CenterHorizontally) {
        Avatar(name = name, avatarUrl = account?.avatarUrl, size = 64.dp)
        first?.let {
            Text(it, style = Fonts.title(), color = Tk.L.fg, textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = Tk.Sp.s3))
        }
        second?.let {
            Text(it, style = Fonts.body(), color = Tk.L.fgMuted, textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 2.dp))
        }
    }
}

/**
 * The balance (spec 4, A3): label (small, fgFaint), the amount as the page's one figure with its currency sign in
 * title size, and the compact Top up capsule at the trailing edge. [amount] is formatMoney's output unchanged (the
 * contract fixtures fix it); [failure] is the existing mapped text shown in its place.
 */
@Composable
private fun BalanceBlock(amount: String?, failure: String?, onRecharge: (() -> Unit)?) {
    // Nothing known yet (or a terminal state that shows no figure): only the way to top up, as before.
    if (amount == null && failure == null) {
        onRecharge?.let { ValueRow(tr("recharge.entry"), onClick = it, titleColor = Tk.L.accentText) }
        return
    }
    Column(Modifier.fillMaxWidth().padding(Tk.Sp.s4), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
        Text(tr("balance.title"), style = Fonts.small(), color = Tk.L.fgFaint)
        // The figure is never cut: with large text the capsule moves under it.
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
            itemVerticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.padding(end = Tk.Sp.s3)) {
                if (amount != null) {
                    val sign = Fonts.title().copy(fontWeight = FontWeight.Normal).toSpanStyle()
                    val firstDigit = amount.indexOfFirst { it.isDigit() }
                    val lastDigit = amount.indexOfLast { it.isDigit() }
                    Text(buildAnnotatedString {
                        if (firstDigit >= 0 && lastDigit >= firstDigit) {
                            val numStart = if (firstDigit > 0 && amount[firstDigit - 1] == '-') firstDigit - 1 else firstDigit
                            if (numStart > 0) withStyle(sign) { append(amount.substring(0, numStart)) }
                            append(amount.substring(numStart, lastDigit + 1))
                            if (lastDigit + 1 < amount.length) withStyle(sign) { append(amount.substring(lastDigit + 1)) }
                        } else {
                            append(amount)
                        }
                    }, style = Fonts.figure(), color = Tk.L.fg)
                } else if (failure != null) Text(failure, style = Fonts.body(), color = Tk.L.fgMuted)
            }
            onRecharge?.let { PrimaryButton(tr("recharge.entry"), onClick = it, compact = true) }
        }
    }
}
