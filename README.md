# AI Workdeck 移动端

个人助理、跨项目日程、现场采集、同步归档与文件管理。四个原生客户端。

本项目自有代码及商业许可主体统一为北京公富信息技术有限公司（BEIJING GONG FU INFORMATION TECHNOLOGY LIMITED）。社区贡献者及第三方的权利声明保持不变。

以下是尚待逐项迁移的现有平台发行登记；代码版权调整不代表商店账号、备案或签名证书已经变更：

| 端 | 技术 | 现有平台登记主体（待迁移） | 覆盖 |
|---|---|---|---|
| iOS | Swift / SwiftUI | 北京京微资易科技有限公司（Team `8WKHZVR2W8`） | 全球 175 个区 |
| 微信小程序 | 原生 WXML / WXSS / TypeScript | 北京京微资易科技有限公司 | 中国大陆 |
| Android | Kotlin / Jetpack Compose | 北京京微资易科技有限公司 | 大陆与国际账号构建 |
| Harmony | ArkTS / ArkUI | 北京京微资易科技有限公司 | 大陆与国际账号 |

iOS 只有一条 App 记录（`com.aiworkdeck.mobile.cn`，2026-09-05 起全球上架）。
香港主体**无法**为大陆区 App Store 做 ICP 备案（港澳台在 MIIT 体系外），
所以大陆区必须用北京主体；早先并存的香港主体国际版被 4.3(a) 判定与它重复，
已并入北京主体（dev-board#445、#446）。

## 个人工作区

登录后可在「个人助理 / 日程 / 项目 / 采集」之间切换，直接提问，无需先选项目。云端订阅、备份和摘要处理授权由服务端校验；最近一次对话与未完成请求按账号隔离恢复。各端的订阅与充值方式见下文「购买与充值」；积分充值不等于订阅。

日程支持跨项目筛选与今天 / 3 天 / 5 天事项。iOS 使用本地通知，Android 使用 WorkManager，Harmony 使用系统代理提醒；这些提醒依据最近同步快照，需打开日程刷新。微信小程序暂未接通后台日程订阅通知。iOS APNs 源码已接入，默认关闭，启用仍须匹配北京主体的 Push 签名配置与后端凭据，本次未改生产签名或部署推送。

具体边界、API 与配置见 [个人工作区说明](docs/specs/2026-10-27-personal-workspace.md) 和 [验证记录](docs/qa/2026-10-27-personal-workspace.md)。

## 购买与充值

服务端按账号校验权益，各端只是付款入口。当前主线：

| 端 | 个人 Pro 订阅 | 积分充值 |
|---|---|---|
| iOS | App Store 自动续期订阅 `pro.monthly.cny.149` | App Store 内购 `credits.cny.50 / 100 / 300` |
| Android 国际版（intl） | 暂无端内购买 | Google Play 消耗型内购，仅国际区账号（契约 `androidPlayRecharge`） |
| Android 国内版（cn） | 暂无端内购买；微信 APP 支付个人 Pro 开发中，服务端开关与契约 `androidWxpayPro` 默认关闭 | 微信 APP 支付，仅大陆账号；通道未开时只给「去小程序充值」说明 |
| 微信小程序 | 只读显示 | 小程序虚拟支付 |
| Harmony | 只读显示 | 无端内支付，只给外部充值说明 |

包晴天律师账号只能在包晴天 App 充值或续费：四端都不显示充值入口，改为显示这条提示。

## 场景

尽调现场需要拍摄资料、取证。手机拍完，照片自动归到你电脑上那个项目的
`现场影像/YYYY-MM-DD/` 目录里。

## 数据流

```
手机拍摄
  ├─ 原图写入应用沙盒（不进系统相册）
  ├─ 立即算 SHA-256，写入时间 / GPS / 设备型号
  └─ 生成 manifest（clientMediaId UUID + 预留 tsaToken 字段）
        ↓  客户端加密（项目密钥，云端拿不到明文）
  分块上传 → addin.aiworkdeck.com（复用 /api/files/{id}/upload）
        ↓  云端中转区：只存密文，7 天 TTL 兜底
  桌面端上线后拉取 → 解密 → 落到 localRoot
        ↓  桌面端 ACK 确认落盘 → 云端立即删除
  手机端标记「已落盘」（界面三段：上传中 / 已暂存 / 已落盘），本地原图不自动删，图集里手动删
```

删除由 **ACK 触发**，不由时间触发。7 天 TTL 只是兜底，两个机制不能混。

## 一致性口径

四端都原生，一致性不靠共享 UI 代码，靠共享契约（API 形状、状态机、文案词典、
设计令牌）。然后**分层**：

契约的机器形态在 `contract/`（真源）；改动规矩见根目录 `CLAUDE.md`。

- **逐像素一致**：取证拍摄流程（相机页、上传队列、归档确认）
- **各自平台化**：导航、设置、文件浏览（iOS 走 HIG，小程序走微信规范）

已知的能力差，不假装等价：

| | iOS | Android | 小程序 |
|---|---|---|---|
| 后台上传 | `URLSession` 后台传输 | WorkManager + 数据同步前台服务 | **不支持**，退出即停 |
| 后台录音 | 支持 | 支持（麦克风前台服务，常驻通知） | 不支持 |
| 录像时长 | 无限制 | 无限制 | `chooseMedia` 最长 60 秒（iOS），`startRecord` 最长 30 秒 |
| 毛玻璃 | `.ultraThinMaterial` 系统级 | 不用，实色 | `backdrop-filter`，安卓中低端机降级为实色 |
| 设备证明 | App Attest | 无 | 无 |

小程序端录像做**连续分段**，并在界面上明示「本端录像为记录用途，证据用途请用 iOS 端」。
分段对证据是瑕疵，不能默默降级。

## 小程序开发

```bash
npm install
npm run typecheck
```

先跑一次 `npm run brand:gen`（生成颜色与品牌文件），再用微信开发者工具打开仓库根目录。`project.config.json`、`miniprogram/app.json` 由 `miniprogram-templates/` 生成，
改页面列表等内容改那里。

自动化走查（IDE 需开启「设置 → 安全设置 → 服务端口」）：

```bash
npm run shot
```

会连上 IDE、截图当前页面到 `shot-index.png`。

## 换品牌

用自己的名称、标识和颜色出包，不改本仓任何文件：见 `docs/BRAND.md`。

## 目录

```
miniprogram/
  styles/tokens.wxss     设计令牌，由 npm run brand:gen 生成，不入库
  styles/glass.wxss      毛玻璃与降级、浮现动效
  utils/layout.ts        顶部/底部安全区度量，全局算一次
  utils/capability.ts    毛玻璃能力探测
  utils/icons.ts         SVG 图标（内联 data URI，不用 emoji）
  components/nav-bar/    自定义导航栏（dark 属性给深色页）
  utils/phase.ts         传输阶段展示层：三段映射 / 计数 / 按日分段 / 删除文案（纯函数，tests/ 里有单测）
  pages/
    gallery/             图集：按项目看、按日分段、列数 / 视图切换、多选删除
ios/                     iOS / Apple Watch，SwiftUI
android/                 Kotlin / Jetpack Compose，cn 与 intl 两个 flavor
harmony/                 ArkTS / ArkUI
docs/specs/              设计文档
```

## 两条踩过的坑

1. **`requiredPrivateInfos` 里写 `chooseMedia` 会让整个 app.json 编译失败**，
   而且 IDE 不报明显错误，表现为小程序永远起不来。那个字段只收位置类接口。
2. **图标 SVG 的颜色不要预先写成 `%23`**，`encodeURIComponent` 会二次编码成
   `%2523`，所有图标静默消失。写原始 `#` 即可。

## 顶部遮挡

所有导航高度来自 `utils/layout.ts` 的全局度量，页面**不许**自己调
`wx.getMenuButtonBoundingClientRect()`。安卓冷启动时该接口可能返回全 0，
度量层已做兜底并会 `console.warn`；真机上看到那条警告说明该机型要单独处理。

## 许可与商标

本仓库是 AI WorkDeck 一揽子开源项目的一部分，与内核仓库 [AI-WorkDeck/aiworkdeck](https://github.com/AI-WorkDeck/aiworkdeck) 遵循同一套安排：

- 代码以 **GNU AGPLv3** 发布（见 [LICENSE](LICENSE)）；商业许可由北京公富信息技术有限公司（BEIJING GONG FU INFORMATION TECHNOLOGY LIMITED）另行提供，见内核仓库的 [COMMERCIAL-LICENSE.md](https://github.com/AI-WorkDeck/aiworkdeck/blob/master/legal/COMMERCIAL-LICENSE.md)。
- 贡献适用内核仓库的 [CLA](https://github.com/AI-WorkDeck/aiworkdeck/blob/master/legal/CLA.md)（对贡献内容的双许可再授权集中于公司主体）。
- 商标：AI WorkDeck 标识（K 形图形）已在中国注册（第 9 类）；「AI WorkDeck」文字为商号与未注册商标（™），受反不正当竞争法保护——见 [TRADEMARKS.md](https://github.com/AI-WorkDeck/aiworkdeck/blob/master/legal/TRADEMARKS.md)。
- 治理与社区：见内核仓库 [GOVERNANCE.md](https://github.com/AI-WorkDeck/aiworkdeck/blob/master/GOVERNANCE.md)。


### 受邀尽调（dev-board #1421）

完整手机 App 内保留原账户与项目目录。客户在“受邀尽调”入口输入律师的邀请码，清单、拍照/选文件、核验反馈与律师复核共用案件库 `/client/` 页面。入口地址由 `contract/capabilities.json` 的 `ddClientPortalUrl` 生成，不在各端手抄；目前仅大陆账户显示入口。

iOS 从工作区列表打开系统应用内浏览器，Android 从首页打开 Custom Tab，鸿蒙从首页或设置打开 ArkWeb 页面；小程序项目列表打开 `web-view`。不把 App 的账户凭据传给网页，不调用原生 SessionStore 登录切换。网页邀请会话保留于当前标签页的 sessionStorage，刷新可恢复；关闭该网页会话后需重新输入邀请码。鸿蒙拍照调用系统相机选择器，普通附件调用文件选择器。

上线必须同时部署新的客户门户和案件库后端；原生构建通过不表示门户已更新。小程序需将门户的 HTTPS 域名按微信业务域名流程登记并真机验证。系统通知由门户/桌面开启权限后呈现；本改动不包含手机 App 已关闭时的 APNs/厂商推送。手机页面的真实拍照、上传与文件下载仍须在新门户部署后验收。
