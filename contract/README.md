# contract/ — 四端共享契约

真源。四端不共享 UI 代码，共享这里的数据与夹具。设计：`docs/specs/2026-09-02-contract-design.md`。

| 文件 | 管什么 |
|---|---|
| `transfer-state.json` | 五态、别名、三桶、迁移表、重试、删除警告等级 |
| `strings.json` | 文案 key → {zh-Hans, en} |
| `tokens.json` | 间距、字号、动效令牌（基准 pt；wxss ×2 rpx；字号 px）。颜色、字体在品牌文件夹；圆角品牌没给时用这里的 |
| `capabilities.json` | 四端能力声明与降级提示键 |
| `api/mobile-v1.yaml` + `PINNED.json` | 服务端 OpenAPI 的钉版副本 |
| `fixtures/` | 黄金向量，四端各自适配跑 |

## 改法

1. 改 JSON（改状态机时同步改 `fixtures/`）
2. `node contract/tools/gen.mjs`
3. 改各端行为代码
4. `node contract/tools/check.mjs && npm test`（iOS 另跑 WorkdeckTests）

## 生成物

`miniprogram/utils/contract/`、`ios/Sources/Contract/`、`android/contract/`、`harmony/contract/`。
文件头带 GENERATED，不要手改。这些入库，与品牌无关。

## 品牌

产品名、公司、域名、颜色、圆角、字体来自品牌文件夹（主仓 `brand/`，说明见那里的 README）。
`brand-kit.lock` 钉住主仓的一个提交，首次用到时自动取到 `.brand-kit/`（不入库）。
`AWD_BRAND_DIR=/绝对路径` 换品牌，不设就是默认品牌。用自己的品牌出包：`docs/BRAND.md`。

- 文案里写 `[[brand]]`，不写产品名；土耳其语、韩语带词尾时写 `[[brand:acc]]` 这类形式，可用的形式见主仓 `brand/forms.json`。
  邮箱写 `[[support.email]]`。`tr()` / `t()` 在显示时替换，先替换品牌再填 `{x}`，用户输入的内容不会被动到。
- 随品牌变的生成物不入库：`miniprogram/styles/tokens.wxss`、`miniprogram/utils/contract/{brand,products}.ts`、`ios/Generated/`、
  `android/generated/`、`harmony/contract/src/main/ets/{Tokens,Brand}.ets`。xcodegen、Gradle、hvigor、`npm test`、
  `npm run typecheck` 与小程序上传都会先跑 `node contract/tools/gen.mjs --brand`；只有用微信开发者工具打开前要自己跑一次 `npm run brand:gen`。

## Personal workspace (2026-10-27)

`assistantConsentVersion` (`2026-12-29`) and `calendarConsentVersion` (`2026-10-27`) are independent: only the assistant asks old-consent users to confirm the #3076 notice again when the server returns `reconfirmRequired: true`. Declining leaves the recorded consent untouched; assistant shutdown sends no consent version. The four clients use the pinned mobile assistant/calendar API and the `personal.*` string family in all 20 locales. APNs `loc-key: personal.reminders` resolves through generated iOS `Localizable.strings`; do not hand-edit those files. APNs is opt-in at build/signing time and defaults off. Calendar reminders are local on iOS, WorkManager-based on Android and system-reminder-based on Harmony; WeChat has no configured background reminder template. See `docs/specs/2026-10-27-personal-workspace.md` for restoration, entitlement and notification boundaries.

## Cloud access and postpaid billing (2026-11-04, dev-board #1704)

`subscriptionActive` remains the actual subscription identity. Clients use optional `cloudAccess.canWrite` for enabling backup, `canUse` for new assistant work and `canRead` for cloud file/calendar reads; only servers without `cloudAccess` use the legacy subscription fallback. A denial never clears device originals, drafts or pending captures. Cloud cleanup is a server lifecycle state, not account deletion or withdrawal of assistant consent.

The account section reads `/api/mobile/billing/cloud-state`; explicit confirmation posts its `billing.policyVersion` to `/api/mobile/billing/postpaid-accept`. Amounts use `cashCurrency` and integer cents, not the former Credits label. Storage and egress prices come from the same server response. Missing egress pricing prevents acceptance. All clients display debt and reminder/cleanup deadlines. App channels without an existing permitted repayment path show status but do not offer activation or a new external payment route: iOS international and Android Play remain restricted by existing channel policy. This is a channel capability boundary, not a subscription gate.

Cloud file downloads first quote the authenticated catalogue resource, display the estimated monetary amount and partial-failure billing notice, then send a new attempt UUID plus the quoted `resourceHash` as `expectedHash`. A failed attempt requires another quote and confirmation; it is not an automatically retried charged download. Successfully downloaded page-scoped previews are reused. Desktop PULL recovery retains its original request UUID and existing billing path. The server is responsible for byte settlement, hash mismatch rejection, duplicate-attempt rejection, free overdue exports and all deletion controls.

Verification covers capability overrides, unchanged subscription identity, legacy consent checks, accepted policy forwarding, account-switch rejection, local draft preservation, quote/hash/attempt routing and existing transfer recovery. Real payments, production cloud cleanup, push delivery and app-store acceptance require separate release verification; local tests do not establish those outcomes.
