# 正式上架流程

## 当前维护范围

自 2026-11-17 起，手机端只维护以下五个渠道（用户明确指示，dev-board#1775）：

| 渠道 | 客户端与发布入口 |
|---|---|
| iOS App Store | iOS；本页流程 |
| Google Play | Android 国际版；[Android 发布说明](../android/README.md) |
| 应用宝 | Android 大陆版；[Android 发布说明](../android/README.md) |
| 微信小程序 | 微信公众平台；本页流程 |
| 鸿蒙 | HarmonyOS 原生端；[鸿蒙发布说明](../harmony/README.md) |

其他商店退出日常维护、适配和更新范围。历史上架材料继续保留供查证，不据此自动下架已有应用。
后续发版清单、渠道资质维护和验收均以这五个渠道为范围。

**撤回在审版本须先经协调会话同意（2026-11-24 起）。** App Store 与 Google Play 的每次撤回都会让版本重新排队；
1.13.0 曾因连续三次撤回重提，一周没有过审。新版本等在审版本过审后另建版本提交，不要用
`appstore-submit` 的 `withdraw` 输入或 Play 回撤去「替换」在审版本，除非协调会话明确同意。

本页介绍 iOS 与微信小程序的商店流程。Android 签名交付见 [android/README.md](../android/README.md)，
鸿蒙见 [harmony/README.md](../harmony/README.md)。iOS 走 App Store 审核，小程序走微信公众平台审核。
TestFlight / 体验版的日常发布见 `fastlane/Fastfile` 的 `beta` 与
`scripts/mp-upload.js`，这份文档只讲**正式上架**。

分工的口径：能用 API 做的都收在 `scripts/asc-listing.py`，凭据从
`fastlane/.env` 读（内容见 `5-Tech/EXTERNAL_SERVICES.md` §6）。剩下几项
Apple 没开放 API，只能在网页做，逐条列在第 3 节——那几项没做完，提审会被挡。

尽调协作的版本安排、在审版本保护和命令见 [本轮发布准备](releases/2026-10-22-dd-client.md)。

```bash
set -a; . fastlane/.env; set +a
.venv/bin/python scripts/asc-listing.py status   # 提审前体检，随时可跑
```

`text`、`category`、`rating` 的 appInfo 写入目标只接受 `PREPARE_FOR_SUBMISSION`
或 `DEVELOPER_REJECTED`（优先前者），以新字段 `state` 为准，兼容旧字段
`appStoreState`。没有符合条件的记录就报错停止，不按返回顺序回退到在售或在审记录；
其他状态需另行核验可编辑性，不能仅因 API 枚举存在就加入白名单。`status` 的只读行为不变。
离线回归：安装 `pyjwt[crypto]` 后运行 `python -m unittest discover -s scripts/tests -p 'test_asc*.py'`，
使用合成响应，不需要凭据或访问 App Store Connect。

## 1. iOS App 的基本信息

| 项 | 值 |
|---|---|
| Bundle ID | `com.aiworkdeck.mobile.cn`（`.cn` 后缀与 App 备案绑定，不可改） |
| ASC App ID | 6803309103 |
| 发布主体 | 北京京微资易（`8WKHZVR2W8`） |
| 上架区域 | **全球 175 个区**（2026-09-05 起） |
| 文案语言 | zh-Hans（主语言）+ en-US（1.0.1 起） |
| fastlane lane | `release`（CI 是 `ci_appstore`） |
| Xcode target | `Workdeck` + `WorkdeckLiveActivity` + `WorkdeckWatch`（scheme `Workdeck`） |

> 历史：iOS 曾有第二条 App 记录（香港主体，`com.aiworkdeck.mobile`，Team
> `X9B97KVA84`），1.0.0(19) 被 4.3(a) Spam 驳回，2026-09-05 起整体并入北京主体，
> 那条 App 记录已删除、工程与 CI 里的对应部分已清理（dev-board#445、#446、#450）。

### 1.1 描述文件

App 是**三个 bundle**：主 App、录音 Live Activity 扩展和 Watch App，
各要一份 App Store 描述文件。三份都不走 `sigh`（Distribution 证书 579SG95VN2 的
私钥是本机 openssl 生成的，fastlane 拿不到），由人在 ASC 建好后进 CI secret。

| Bundle ID | 描述文件名 | 来源 |
|---|---|---|
| `com.aiworkdeck.mobile.cn` | `AI WorkDeck AppStore` | 人工在 ASC 建，CI secret `APPSTORE_PROFILE_B64` |
| `com.aiworkdeck.mobile.cn.LiveActivity` | `AI WorkDeck LiveActivity AppStore` | 用 ASC API 建（同一张 Distribution 证书 579SG95VN2），CI secret `LA_PROFILE_B64`；文件与 ID 见总表 §6.7 |
| `com.aiworkdeck.mobile.cn.watchkitapp` | `AI WorkDeck Watch AppStore` | CI secret `WATCH_PROFILE_B64`；文件与 ID 见总表 §6.7 |

扩展的描述文件或 secret 缺失时，`ci_appstore` 会在 exportArchive 因扩展没有描述文件
而失败——先把 secret 补上再跑。

## 1.2 品牌配置上线后的首次发版：真机必查

品牌配置（PR #279 至 #285）后的第一个商店版本，每个平台提审前各做一次，用**正式签名**的包和真机，结果写进发版卡。
全部通过后可删掉本节。

每个平台的步骤相同：装**商店现版** → 登录 → 拍一张照片、录一段音，断网留一件在待传队列 → 覆盖升级到新包（不卸载）→ 打开。
通过的标准：仍是登录状态；照片、录音、待传件和当前项目都在；联网后待传件传完；语言与开关设置没变。

- [ ] iPhone（TestFlight 覆盖商店版），配对了 Apple Watch 的话手表上的录音也要能同步过来
- [ ] 安卓大陆版（签名 APK 覆盖应用宝版）
- [ ] 安卓国际版（Play 内部测试轨道覆盖商店版），用海外版账号登录
- [ ] 微信小程序（体验版覆盖线上版；看登录、图集与待传队列）
- [ ] 鸿蒙（AGC 测试版覆盖线上版）
- [ ] 安卓大陆版另做一次真实微信支付：付款后自动回到 App，并显示到账（回调改成了别名，模拟器只验证过能打开）

## 2. 命令序列

先读 ASC 的当前版本状态。存在正在审核的版本时，可以上传下一版本的 TestFlight 构建，
但不要直接运行 `setversion` / `text` / `attach`：脚本没有找到可编辑版本时会返回最新版本，
可能选中现有审单。等待现有版本上架，再创建本次版本记录并核对版本号后继续。

**先看打包机的系统**：`sw_vers` 显示 beta（BuildVersion 形如 `26A5421a`，
数字长、小写字母结尾）就**不要在本机打正式包**——包里的 `BuildMachineOSBuild`
会带 beta 系统号，提审必被 ITMS-90111 打回，Xcode/SDK 是正式版也救不回来
（2026-09-01 三个包实测；Apple 邮件只提 Xcode/SDK，别被带偏）。本机是 beta 时
走 CI：push 一个 commit message 含 `[appstore]` 的提交，GitHub Actions 会在
发行版 macOS 上打包上传（`.github/workflows/appstore-build.yml`，签名材料在
repo secrets，lane 是 `ci_appstore`）。

```bash
set -a; . fastlane/.env; set +a

# 打包并上传（构建号自动取线上最大值 +1）——仅当本机是发行版 macOS
fastlane ios release

# 等构建处理完（几分钟，ASC 上从 PROCESSING 变 VALID），然后挂版本
.venv/bin/python scripts/asc-listing.py attach <构建号>

# 文案 / 分级 / 定价 / 区域（已经跑过一遍，改了再跑）
# 每版的更新说明写在 release-notes/<appstore|googleplay|harmony>/<语言>.txt；其余商店文案在主仓 brand/aiworkdeck/store/。
# fastlane/metadata、android/store/listing、harmony/store/listing 由脚本生成，不要改那里。
.venv/bin/python scripts/asc-listing.py text
.venv/bin/python scripts/asc-listing.py rating
.venv/bin/python scripts/asc-listing.py price
.venv/bin/python scripts/asc-listing.py availability

# 体检 → 提审
.venv/bin/python scripts/asc-listing.py status
.venv/bin/python scripts/asc-listing.py submit --yes
```

`submit` 不加 `--yes` 只打印将要提交什么，不会真提交。

`release` 与 `beta` 走的是**同一条上传通道**：ASC 里 TestFlight 与
App Store 共用同一批构建，选哪个发布是版本记录那边的事。一度改用
`upload_to_app_store`（deliver）一把梭，fastlane 2.235.0 上它在 spaceship 解析
回包时抛 `No data`（上游已知问题），而升 fastlane 会连带动到现役的 beta lane，
所以 App Store 侧全部改成直接打 REST API。

## 3. 只能在网页做的几项

Apple 没开放 API，或属于必须由人做的声明。**这几项不做完，提审必被挡。**

### 3.1 App 隐私（营养标签）

ASC →「App 隐私」→ 逐项勾。按代码实际行为，答案是：

| 数据类型 | 用途 | 是否关联身份 | 是否用于追踪 |
|---|---|---|---|
| 联系信息 → 邮箱地址 | App 功能 | 是 | 否 |
| 联系信息 → 电话号码 | App 功能 | 是 | 否 |
| 位置 → 精确位置 | App 功能 | 是 | 否 |
| 用户内容 → 照片或视频 | App 功能 | 是 | 否 |
| 用户内容 → 音频数据 | App 功能 | 是 | 否 |

依据：手机号/邮箱是登录标识；GPS 坐标与精度写进每张影像的归档信息
（`CaptureManifest`）；照片/录像/录音经中转区传到桌面端。没有广告标识符、
没有第三方分析 SDK，所以「用于追踪」一律否。

### 3.2 中国大陆 ICP 备案号

ASC → App 信息 →「App Store 法规和许可 / 中国大陆 ICP 备案号」填
`京ICP备2024096997号-13A`。会自动与工信部库比对**App 名称与主体**，
必须逐字一致——所以应用名不能改动，保持 `AI WorkDeck`。

### 3.3 审核联系信息与演示账号

`fastlane/metadata/review_information/` 下有三个 `.example`，
复制成同名 `.txt` 填写（实文件已 gitignore，公开仓不收个人信息与凭据）。

**2026-11-12 起 App 内不再有「应用商店审核」入口**（mobile#112）：审核员与普通用户一样，
在登录页用**审核专用账号 + 密码**登录。因此每次提审前确认：

- 审核专用账号已设密码（官网「忘记密码 / 首次使用」流程设置，需能收该邮箱或手机号的验证码）；
  `demo_user.txt` 填账号、`demo_password.txt` 填**密码**（不再是固定码）。
- 审核权益（`grant-review-access`）仍有效；给已有授权的审核号加密码不影响已记录的授权。

服务端的固定验证码旁路（`config/ReviewAccountGate`，aiworkdeck#680）**保留**：Office 插件的
Microsoft 审核只能走验证码登录，`grant-review-access` 也靠它登录审核号。它的启用方式如下（历史说明）：

1. 选一个审核专用标识（邮箱或手机号）。**不要用真人账号的邮箱/手机号**——那 6 位码
   是写在 ASC 审核备注里给外部人看的，绑到真人账号上就等于把真账号的钥匙给出去。
   不需要事先注册：旁路命中时会给这个标识建一个专用空账号
   （`UserService#findOrCreateReviewAccount`，displayName `App Review`）。

   > 早先一版要求「事先注册好并验过邮箱」，那条路走不通：`verified_email` 全仓
   > 只有登录后绑定一处写入，等于必须绑到真人账号上。已改成建号（aiworkdeck#682）。

2. 在 `/opt/aiworkdeck/cloud/env` 追加两行，然后重启：

   ```
   AUTH_REVIEW_ACCOUNT_IDENTITY=appreview@example.com
   AUTH_REVIEW_ACCOUNT_CODE=246813
   ```

3. 把这个标识与固定码写进 `review_information/demo_user.txt`、
   `demo_password.txt`。

**审核员登录之后还会撞一堵墙**：项目列表来自桌面端推的目录镜像，新账号是空的，
项目选择页的空状态写着「在电脑上用同一手机号登录并保持运行」——审核员没有桌面端，
到不了取景页。真实新用户第一次打开撞的是同一堵墙。上线前必须解掉，两条路见
dev-board#345 的讨论（给审核账号种一个项目 / App 支持无项目先拍）。

审核结束后清空 `AUTH_REVIEW_ACCOUNT_IDENTITY` 即可关掉旁路。

### 3.3.1 顺带：邮箱登录开关

**已开（2026-09-01）**：北京 ECS `/opt/aiworkdeck/cloud/env` 里已加
`MAIL_PASSWORDLESS_LOGIN_ENABLED=true` 并重启，实测未注册地址回 `code 0`，
短信那条不受影响。原 env 备份在同目录 `env.bak-20260901-mailpwdless`。
下面留作重装机器时的参考。

邮箱登录是境外审核员与境外用户唯一能用的登录方式，服务端默认关着。同一个 env 文件里：

```
MAIL_PASSWORDLESS_LOGIN_ENABLED=true
```

`mail.passwordless-login-enabled` 只是**其中一个**条件，还要至少一条发信通道是
开的（`MAIL_DOMESTIC_ENABLED` 走阿里云、`MAIL_GLOBAL_ENABLED` 走 Resend）——
两者缺一，`passwordlessActive()` 都是 false，报的还是同一句「邮箱登录未启用」，
从报错分不出是哪一个。审核员的邮箱多半是境外域名，所以 `MAIL_GLOBAL_ENABLED`
这条尤其要确认。

改完重启并验证：

```bash
sudo systemctl restart aiworkdeck-cloud
journalctl -u aiworkdeck-cloud -n 50 --no-pager
# 拿一个**没注册过**的地址探开关：回 code 0 说明开关已开（未注册地址后端
# 静默不发信但照常回成功，这是防账号枚举，不是发信成功）
curl -s -X POST https://addin.aiworkdeck.com/api/auth/mail-login/send-code \
  -H 'Content-Type: application/json' -d '{"email":"nobody@example.com"}'
# 再拿一个**已注册并验过邮箱**的地址试，确认真能收到信
```

### 3.4 截图

ASC → 版本 → 媒体，或用 deliver 传 `fastlane/screenshots/`。
尺寸要 6.9"（1320×2868，iPhone 17 Pro Max / 16 Pro Max），至少一张。

**必须用真机拍。** 模拟器里取景框是纯黑（没有摄像头）、影像库是空缩略图，
拿这种图上架既难看也不实。真机上把演示项目拍几张，再截这几屏：

- 取景首页（照片模式，有实时取景与底部 SHA-256 / GPS / 时间戳标识）
- 影像库（有内容的九宫格，能看见待传/传输中/已抵达三种状态点）
- 上传队列
- 设置页

`AppModel` 里有 `-AWDScreenshotMode` 启动参数（**只编进 Debug**），跳过登录
直接摆出 `DemoData` 的项目与统计，省得为截图去准备账号；影像本身仍需真拍。

## 4.0 微信小程序版本记录（每次上传都加一行）

小程序版本号跟随 iOS 版本线（1.12.x）。每次用 `scripts/mp-upload.js` 上传，都在下表加一行：版本、提交、日期、审核结果。上传前先在公众平台「版本管理」核对线上版本，新版本号必须高于线上版本。

| 版本 | 提交 | 上传日期（北京时间） | 审核结果 |
| --- | --- | --- | --- |
| 1.12.1 | 未记录（ci机器人1 上传） | 2026-11-11 | 线上版本，2026-11-11 起。备注：「修复：未开通云端存储时选「临时项目」上传失败…订阅页说明 Apple 地区不可购的原因」 |
| 1.12.2 | 未记录 | 2026-11-16 提审 | **审核不通过**：「小程序登录环节，需为用户提供显著有效的可取消/拒绝或返回按钮，不得反复弹窗或强制用户进行登录才能体验」。修改指引：[关于收集用户手机号码授权登录案例解析和整改建议](https://developers.weixin.qq.com/community/develop/doc/0000ccf58c05402478534e85f61809) |
| 0.40.0 | `16ce213` | 2026-12-11 11:45 | 只上传为开发版本，未提审。版本号低于线上版本，作废，由 1.12.3 取代 |
| 1.12.3 | `031e391`（#210 姓名修复 + #212 访客模式 + #213 注册/首次使用改为复制地址） | 2026-12-11 13:36 上传；2026-12-12 15:14 提审 | **审核不通过**（2026-12-12，audit_id 567956692）：「小程序内服务强制引流至其他渠道才能体验，或小程序无实质功能仅用于跳转导流，属于纯导流小程序，请完善核心功能闭环后重新提审。」审核截图是未登录的「助理」页：只有功能介绍和登录，点用户协议/隐私政策只复制链接。提审时选「无需登录账号即可使用」；版本描述 = 下方备注 + 补充说明；隐私、域名、类目未改）。同版本号覆盖了 13:20 从 `6866fe2` 的那次上传。备注：「修复：手机号注册且未设昵称的用户，名字位置显示“已登录”，手机号移到第二行；未登录可浏览功能介绍和设置，登录页可取消」 |
| 1.12.4 | `b601f9a`（#224 未登录采集闭环 + 小程序内协议页 + 去掉全部复制链接） | 2026-12-12 21:4x 上传（ci机器人1）；2026-12-12 21:49 提审 | **审核通过，2026-12-13 15:38 发布**，2026-12-15 被 1.12.5 取代（提审选「无需登录账号即可使用」；隐私「采集用户隐私」未改；未加急；附 4 张渲染图：首页采集、拍摄页、用户协议、登录说明）。补充说明：「修复审核意见：未登录即可使用核心功能。打开后首页即「采集」，点「开始采集」可拍照、录像或录音，内容保存在本机，可在拍摄页左下角资料库查看、删除或存到相册。登录（可选）后可按项目归档到电脑端 AI WorkDeck。用户协议与隐私政策在首页底部及设置中直接查看，不再复制外部链接。」真机走查未做（无设备，见 CHECKLIST MP4.3）。2026-12-13 开发负责人在微信开发者工具模拟器里走查 1.12.4（未登录，en，iPhone 12/13）发现两处问题：F1 用户协议/隐私政策页顶部原生导航栏黑底黑字，看不到标题和返回箭头；F2 访客「返回」按钮盖住了拍摄页左下角资料库缩略图。由 1.12.5 修复；1.12.4 已先行上线，问题由 1.12.5 修复。 |
| 1.12.5 | `4db35f1`（#226 协议页显示标题与返回箭头 + 访客返回按钮不再盖住资料库） | 2026-12-13 08:51 上传（ci机器人1） | **审核通过并发布**：2026-12-13 15:43 提审，审核结果「审核通过待发布」；2026-12-15 07:59（北京时间，公众平台发布时间）全量发布，公众平台读回线上版本 1.12.5。2026-12-24 被 1.12.6 取代。隐私、域名、类目未改，未加急。上传前模拟器走查通过：en/zh × iPhone 12/13、Pixel 9 全部步骤通过，4 次运行网络请求 0、剪贴板写入 0（证据 readiness/mobile/catchup-20261211/mp-1.12.5-walk/）。真机上从预览长按保存未验证。 |
| 1.12.6 | `55f5aaf`（#232 项目、日程、助理三个标签页各以本页内容开头） | 2026-12-22 上传（ci机器人1）；2026-12-22 11:53 提审 | **审核通过并发布**：2026-12-24 18:26:54 发布，2026-12-29 公众平台读回线上版本 1.12.6，没有在审版本。提审设置与 1.12.5 相同，版本描述按本次改动更新。上传前在微信开发者工具里走查（未登录，zh-Hans），网络请求和剪贴板写入为 0（证据 readiness/mobile/mp-v03-walk-20261222/）。 |

登录规则（来自 1.12.2 的驳回）：未登录时打开小程序，主页面直接以访客状态显示，不跳转、不弹登录；只有点了需要账号的功能才进登录页，并且登录页始终有「暂不登录」，开始页也有「暂不登录」。不使用 `open-type="getPhoneNumber"` 授权。测试：`tests/guest-login.test.ts`、`tests/guest-pages.test.ts`（全部页面未登录打开：不跳登录、不发请求、不弹窗）。没有配置业务域名，所以小程序里不用 web-view 打开官网。

核心功能闭环（来自 1.12.3 的驳回，「纯导流」）：未登录也必须有一项完整可用的功能——采集（拍照、录像、录音 → 存在手机上 → 资料库查看/删除/存相册），不发任何请求、不做 AI 整理；登录只在用户要归档到项目时出现。用户协议与隐私政策在小程序内显示（`pages/legal`），不复制外部链接；官网法律页改了就跑 `node scripts/sync-mp-legal.mjs` 再提交。整个小程序不许出现 `setClipboardData`，也不许把用户推到别处（`tests/guest-pages.test.ts` 扫全部源码）。登录页的「首次使用 / 设置密码」「忘记密码」在页内弹出说明（账号和密码在电脑端或官网用手机号开通/重设，之后回小程序用密码登录），主按钮「暂不登录，继续采集」；原复制官网地址的 account / download 页已删除。

审核说明（补充说明）参考稿，提审时贴：「本小程序无需登录即可使用核心功能：打开后首页即「采集」，点「开始采集」进入拍摄页，可拍照、录像或录音；拍摄内容保存在本机，可在左下角资料库查看、删除或保存到相册。登录（可选）后可将资料按项目归档到电脑端 AI WorkDeck。用户协议与隐私政策可在首页底部及设置中直接查看。」

## 4.1 Android 版本记录（Google Play）

| 版本 | 提交 | 提审日期（北京时间） | 结果 |
| --- | --- | --- | --- |
| 1.8.0 (15) | `f5abd25` | 2026-12-15 | **已发布**，2026-12-15 审核通过并上线，覆盖 177 个国家和地区 |

## 4.2 iOS 版本记录（App Store，每次提审都加一行）

| 版本 | 提交 | 提审时间（北京时间） | 结果 |
| --- | --- | --- | --- |
| 1.16.1 (56) | `a345565c` | 2026-12-31 00:46:59 | **等待审核**（2026-12-31 00:47 读回）。发布方式由 1.16.0 沿用的手动改为过审后自动发布。本次只改更新说明；简介、截图、审核账号和备注、隐私、年龄分级未动。审核账号本次没有实际登录验证；与 12-26 提交、已过审的 1.16.0 是同一组。没有测：真机、商店签名包从线上版本覆盖升级。不含 #307、#308，更新说明已提示换账号后仍能看到前一个账号的照片和项目名 |

### 3.5 每次提审前：读中国大陆两项合规状态

ASC → AI WorkDeck → App 合规（App Compliance），读中国大陆的两项：

- 安全评估（Security Assessment）
- AI 生成或合成内容（AI Generated or Synthetic Content）

两项都是 Active 才提审，并把读到的状态、最后更新日期和读的时间记到 dev-board#1777。
有一项被拒绝，或要求补材料：停止 iOS 提审，先上报；安卓照常。只读，不在这一页改材料。

## 4. 微信小程序提审（以下为历史 0.29.0 操作记录）

以下记录不代表当前线上版本或登录方式。每次发版先核对公众平台版本管理和当前应用的实际登录入口；
尽调协作还需配置并真机验证 `case.aiworkdeck.com` 的业务域名，不能用开发工具的 `urlCheck: false` 代替。

小程序的提审与发布只能维护者在公众平台手点，`scripts/mp-upload.js` 只负责
把包传到「版本管理」。0.29.0 已上传并已设为体验版（2026-08-31）。

1. 公众平台 → 管理 → 版本管理 → 开发版本 0.29.0 →「提交审核」。
2. 填**功能页面**（最多 5 个）。当前值得报的：`pages/start/start`（扫码引流
   落地页）、拍摄页、影像库、上传队列、设置。
3. 类目要与已选服务类目一致；说明里写清「现场拍摄与归档，面向企业尽调/审计场景」。
4. **测试账号**：不提供。自 1.12.3 起所有页面未登录即可以访客状态打开，登录页始终有
   「暂不登录」，也不再使用 `getPhoneNumber` 授权（见上方登录规则）。补充说明里写明
   「无需登录即可查看全部页面」；审核方若要账号再按 owner 决定另行处理。
5. 隐私保护指引与服务器域名在 2026-08-31 已配好（dev-board#305），提审前扫一眼没被改回去。

发布之后还有一步：dev-board#305 的 `WX_START_MINIAPP` 开关要等**正式发布版
存在**才能置 1——URL Link 对只有体验版的小程序返回 85079，体验版也不行。

## 5. 过审之后

版本默认「过审自动上架」（`releaseType: AFTER_APPROVAL`，`setversion` 的默认值），
过审后不用人去点发布。只有要把 iOS 与其他端凑到同一天放出去时，才用
`setversion manual` 改成手动发布。已在审的版本也能改：跑 `appstore-release-type`
工作流（auto / manual），它只改发布方式。
要在提审时就定为手动发布，`appstore-submit` 选 `release: manual`：它在提审之前写好 MANUAL，
不会出现先按自动发布进审、再改成手动之间的空档。
