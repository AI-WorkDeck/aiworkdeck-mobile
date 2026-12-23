package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.BillingBalance
import com.aiworkdeck.mobile.services.CloudAccess
import com.aiworkdeck.mobile.services.MediaUsage
import com.aiworkdeck.mobile.services.PostpaidBilling
import com.aiworkdeck.mobile.services.PostpaidState
import com.aiworkdeck.mobile.services.StoragePrice
import com.aiworkdeck.mobile.services.SubscriptionBalance
import com.aiworkdeck.mobile.services.Loc
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime

/**
 * 上架截图模式。对位 iOS 的启动参数 `-AWDScreenshotMode` 与鸿蒙的 `--ps awdShots 1`：
 *
 *   adb shell am start -n <pkg>/com.aiworkdeck.mobile.MainActivity --ez awdScreenshot true  (brand-ok: code namespace)
 *
 * **只在 debug 构建里成立**——[configure] 第一行看 `BuildConfig.DEBUG`，release 包里
 * [enabled] 永远是 false，这套假状态进不了发行二进制。
 *
 * 它只解决模拟器上截不出图的三件事，别的一概不碰：
 * 1. 没有服务端会话也能进主界面（截图不该依赖一个会过期的审核账号）；
 * 2. 模拟器没有相机与 GPS——取景区改用一张静态现场照，定位给一个固定精度；
 * 3. 选项目页的列表来自桌面端上报，截图机器上没有桌面端，这里直接给三条演示项目。
 *
 * 影像本身不在这里造：图集/队列/查看器读的是应用私有目录里的 manifest 与原件，
 * 由 `scripts/store-shots/capture-android.sh` 用 `run-as` 灌进去（安卓能从主机写沙盒，
 * 不必像鸿蒙那样把种子图打进包里）。
 */
object ScreenshotMode {
    /** `am start --ez awdScreenshot true` 的 extra 名。 */
    const val EXTRA: String = "awdScreenshot"

    /** `--es awdScreen queue` 的 extra 名。直接落到某一屏，免得靠坐标点。 */
    const val EXTRA_SCREEN: String = "awdScreen"

    /** `--es awdLocale en-US` 的 extra 名：截哪种语言的商店图（Q17/M44）。不给就跟系统。 */
    const val EXTRA_LOCALE: String = "awdLocale"

    /**
     * `--ez awdDemo true`: the visual-upgrade review seed (dev-board#2528). Adds a person's name, a balance, an active
     * subscription with usage and cloud usage to the Account sheet. Store-shot runs never pass it, so no money
     * figure reaches a store screenshot.
     */
    const val EXTRA_DEMO: String = "awdDemo"

    /** `--es awdAssistant empty|thinking|answer|failed`: which Assistant state the `assistant` screen opens in. */
    const val EXTRA_ASSISTANT: String = "awdAssistant"

    /**
     * `--es awdSheet recharge|pro|play|postpaid|notice|language|delete|backup|backupFirst`: a sheet or layer opened on
     * top of the `settings` screen at launch (visual-upgrade review shots).
     */
    const val EXTRA_SHEET: String = "awdSheet"

    /**
     * `--es awdCalendar events|empty|gate|detail`: a seeded Calendar on the `calendar` screen.
     * `--ez awdFirmFixture true`: the firm portal answered in-process with a fictional firm ([FirmFixture]); with
     * `--es awdScreen reviews|matter|signoff|reply|edit|conversation` the Reviews tab or a matter layer opens.
     */
    const val EXTRA_CALENDAR: String = "awdCalendar"
    const val EXTRA_FIRM_FIXTURE: String = "awdFirmFixture"

    /** `--ez awdWalkthrough true`: single-process debug walkthrough (Privacy -> Login -> Assistant -> ...). */
    const val EXTRA_WALKTHROUGH: String = "awdWalkthrough"
    var walkthrough: Boolean = false
        private set

    /** `--es awdName <name>`: the review seed's display name, e.g. a long Chinese name for the Account header. */
    const val EXTRA_NAME: String = "awdName"
    var demoName: String? = null
        private set

    var sheet: String? = null
        private set
    var calendarState: String? = null
        private set
    var firmFixture: Boolean = false
        private set

    var demo: Boolean = false
        private set

    var assistantState: String? = null
        private set

    /** 要落到哪一屏：null / "home" / "queue" / "library" / "viewer" / "settings" / "files" / "firm" / "assistant" / "calendar"。 */
    var screen: String? = null
        private set

    /** 静态取景图的固定落点，capture 脚本每屏换一张。 */
    const val STAGE_FILE: String = "screenshot-stage.jpg"

    var enabled: Boolean = false
        private set

    /** The run chose its language (`awdLocale`): returning to the foreground must not re-resolve it from the phone. */
    var localeForced: Boolean = false
        private set

    /** Stand-in session for the projects screen, which is opened only with a session. Never sent: the list is [projects]. */
    const val SESSION: String = "screenshot-session"

    /** 取景区要贴的那张现场照；脚本没灌图时为 null，界面退回原来的相机预览。 */
    var stage: File? = null
        private set

    /**
     * 归档日期。界面上那行归档路径本来取「今天」，截图要的是规格里固定的 2026-09-12
     * （种子件的拍摄日期也是这天）——拨模拟器的系统时钟会把 system_server 拽 ANR，
     * 不如在这里给一个定值，哪天重跑都截得出同一张。
     */
    const val ARCHIVE_DATE: String = "2026-09-12"

    /** 固定定位：上海人民广场附近，精度 5 米（§2 第 1 屏要「±5 米」）。 */
    val loc: Loc = Loc(31.23041, 121.47370, 5.0)

    /** 演示名跟着界面语言走：简体、繁体各一套，其余语言用英文那套。全是虚构名称。 */
    private val names: Pair<List<String>, String>
        get() = when (L10n.locale) {
            "zh-Hans" -> listOf("华创科技 A 轮尽调", "恒达制造 验厂", "南山路 12 号 工程验收") to "演示账号"
            "zh-Hant" -> listOf("華創科技 A 輪盡調", "恆達製造 驗廠", "南山路 12 號 工程驗收") to "示範帳號"
            else -> listOf("Huachuang Tech Series A diligence", "Hengda factory audit", "12 Nanshan Road site acceptance") to "Demo account"
        }

    val account: AccountUser
        get() = if (demo) demoAccount else AccountUser(id = 1, username = "demo", displayName = names.second)

    /** A made-up person for the review seed: a three-character Chinese name, or a Latin first and last name. */
    private val demoAccount: AccountUser
        get() = when (L10n.locale) {
            "zh-Hans", "zh-Hant" -> AccountUser(id = 1, username = "13800007301", displayName = demoName ?: "林嘉禾")
            else -> AccountUser(id = 1, username = "alex.morgan@example.com", displayName = demoName ?: "Alex Morgan")
        }

    /** Review-seed money and usage (only with [demo]): balance, an active subscription, relay and cloud storage. */
    val demoBalance: BillingBalance
        get() = BillingBalance(balanceCents = 1_091_423, currency = "CNY", subscription = SubscriptionBalance(active = true,
            availableCents = 20_290, monthlyLimitCents = 74_500, monthlyUsedCents = 54_210, weeklyLimitCents = 20_000, weeklyUsedCents = 14_200))
    /** Review-seed Pro quote (only with [demo]); the shape of the server's answer, not a price promise. */
    val demoProQuote: com.aiworkdeck.mobile.services.ProQuote
        get() = com.aiworkdeck.mobile.services.ProQuote(available = true, skuId = "demo-pro", amountCents = 6_800, standardAmountCents = 9_800,
            introEligible = true, introRemainingMonths = 2, days = 30)
    /** Review-seed Google Play tiers (only with [demo]): the emulator has no Play store. */
    val demoPlayTiers: List<com.aiworkdeck.mobile.services.PlayTier>
        get() = listOf(1_000, 3_000, 10_000).map { com.aiworkdeck.mobile.services.PlayTier("demo_$it", it, "US$" + "%.2f".format(java.util.Locale.ROOT, it / 100.0)) }
    /** Review-seed backup consent: `backupFirst` = not decided yet (first run), otherwise on. */
    val demoBackup: com.aiworkdeck.mobile.services.BackupConsent
        get() = com.aiworkdeck.mobile.services.BackupConsent(enabled = sheet != "backupFirst", decided = sheet != "backupFirst", subscriptionActive = true)
    val demoUsage: MediaUsage
        get() = MediaUsage(usedBytes = 46L * 1024 * 1024, quotaBytes = 200L * 1024 * 1024,
            persistentUsedBytes = 1_240L * 1024 * 1024, persistentQuotaBytes = 3L * 1024 * 1024 * 1024, persistentQuotaAvailable = true)
    val demoPostpaid: PostpaidState
        get() = PostpaidState(
            PostpaidBilling(policyVersion = "demo", accepted = false, acceptEnabled = true, unit = "CNY", cashCurrency = "CNY",
                creditLimitCents = 0, debtCents = 0, reservedCreditCents = 0, availableCreditCents = 0,
                storagePrice = StoragePrice(0, "CNY", 0, 1L shl 30)),
            CloudAccess(canUse = true, canWrite = true, canRead = true, reason = "subscription"))

    /** Made-up calendar items for the `calendar` review screen (`awdCalendar`), in the interface language. */
    val demoCalendarTitles: List<String>
        get() = if (L10n.locale.startsWith("zh")) listOf("核对证据清单", "提交验厂报告初稿", "与客户确认补充材料", "工程验收现场踏勘")
            else listOf("Check the evidence list", "Send the factory audit draft", "Confirm missing documents with the client", "Site acceptance walk-through")

    /** One made-up exchange for the `assistant` screen; the answer uses inline Markdown as the model does. */
    val assistantExchange: Pair<String, String>
        get() = when (L10n.locale) {
            "zh-Hans", "zh-Hant" -> tr("personal.suggest.today") to
                "今天有两件事要处理：\n\n1. **14:30** 核对华创科技 A 轮尽调的证据清单，确认每份材料的来源与页码。\n2. 下午五点前把缺失材料清单发给客户，*逾期未补的要提醒*。\n\n依据来自项目摘要 `尽调底稿 v3`。"
            else -> tr("personal.suggest.today") to
                "Two things need you today:\n\n1. **2:30 pm** Check the evidence list for the Huachuang Series A diligence: source and page for each document.\n2. Send the client the list of missing documents *before 5 pm*.\n\nBased on the project summary `Diligence workpaper v3`."
        }

    /** 选项目页的三条演示项目，名称取自 `docs/specs/2026-09-13-store-assets-design.md` §3。 */
    val projects: List<RelayProject>
        get() = names.first.mapIndexed { i, name ->
            RelayProject(deviceId = "dev-shots", deviceName = "MacBook Pro", key = "p-${i + 1}", name = name)
        }

    /** 水印那行时刻：对齐最后一件种子的拍摄时间，免得画面上一半 09-12 一半今天。 */
    private val STAMP: Instant = OffsetDateTime.parse("${ARCHIVE_DATE}T15:16:49+08:00").toInstant()

    fun stamp(now: Instant): Instant = if (enabled) STAMP else now

    /** 归档路径与选项目页提示上的日期：截图模式给定值，平时还是今天。 */
    fun archiveDate(): String = if (enabled) ARCHIVE_DATE else LocalDate.now().toString()

    fun configure(on: Boolean, screen: String?, filesDir: File, locale: String? = null, demo: Boolean = false, assistant: String? = null,
                  sheet: String? = null, calendar: String? = null, firmFixture: Boolean = false, name: String? = null, walkthrough: Boolean = false) {
        if (!BuildConfig.DEBUG || !on) return
        enabled = true
        this.walkthrough = walkthrough
        this.sheet = sheet
        demoName = name?.takeIf { it.isNotBlank() }
        calendarState = calendar
        this.firmFixture = firmFixture
        this.demo = demo
        assistantState = assistant
        localeForced = locale != null
        if (locale != null) L10n.locale = L10n.normalize(locale)
        this.screen = screen
        stage = File(filesDir, STAGE_FILE).takeIf { it.exists() }
    }
}
