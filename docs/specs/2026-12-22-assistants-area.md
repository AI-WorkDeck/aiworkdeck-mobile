<!-- SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# 手机「助理」区：键、状态与夹具（dev-board#2588）

iOS 与 Android 照本文件写界面。文案在 `contract/strings/`，色调在 `contract/tokens.json` 的 `AvL` / `AvD`，夹具是 `contract/fixtures/assistants.json`。小程序与鸿蒙只有生成物变化，没有这个功能。

## 0. 手机上存什么

隐私政策写的是「对话由电脑处理并保存在电脑本机」。所以列表、交办、待你决定、对话、草稿一律只在内存里：进程活着就留着（返回、切标签、重建界面都不丢），退出登录、注销、切区即清。磁盘上最多只有「上次打开的对话编号」，不存任何文字；iOS 存这一项，Android 什么都不存，重开后取最近一段对话。未发出的消息随进程消失，所以它的 `requestId` 也不落盘。网络层同样不留：iOS 用 `urlCache = nil` 的专用会话，Android 的 OkHttp 没有配置缓存。

## 1. 可复用的既有键

| 键 | 用途 |
|---|---|
| `personal.assistant` | 只在列表未开放时用：「助理」页退回原来的云端个人助理，页标题照旧。底部标签名已改用 `assistants.tab` |
| `personal.newChat`（新对话） | 对话页「新对话」 |
| `personal.send`（发送） | 发送按钮的无障碍名 |
| `personal.copyMessage`（复制） | 复制一条消息 |
| `personal.copied`（已复制） | 复制后的提示 |
| `personal.notSent`（没发出去） | 消息没发出去（配 `project.retry` 重发同一 `requestId`）；选项没提交成功 |
| `personal.aiGenerated`（AI生成内容） | 回答下的 AI 生成标识，与现有对话页同一处理 |
| `firm.inbox.inProgress`（进行中） | 交办分组「进行中」 |
| `project.retry`（重试） | 重试按钮 |
| `common.refresh`（刷新） | 下拉刷新的无障碍名 |
| `common.loading`（加载中…） | 加载中的无障碍名 |
| `common.cancel`（取消） | 接受确认里的取消 |
| `common.back`（返回） | 返回 |
| `error.rateLimited`（操作太频繁，稍等一分钟再试） | 发送太频繁 |
| `error.unauthorized`（登录已失效，请重新登录） | `code: 4010`，走现有的登录失效处理 |

看过但没有复用：`error.serviceUnavailable`（说的是服务，不是电脑）、`firm.inbox.needsYou`（「待你处理」，与「待你决定」不是一个词）、`firm.matter.conversation`（带数量）、`home.desktop.offline`（只有状态，没有下一步）。

## 2. 完整键清单

| 键 | zh-Hans | en |
|---|---|---|
| `assistants.title` | 助理 | Assistants |
| `assistants.tab` | 助理 | Assistants |
| `assistants.personal` | 手机个人助理 | Phone assistant |
| `assistants.pendingCount` | 待你决定：{count} | Needs you: {count} |
| `assistants.offline` | 电脑不在线。打开电脑上的 AI WorkDeck 后可用。 | Your computer is offline. Open AI WorkDeck on it to continue. |
| `assistants.noDesktop` | 在电脑上用同一账号登录 AI WorkDeck 后可用。 | Sign in to AI WorkDeck on your computer with this account to continue. |
| `assistants.updateDesktop` | 请把电脑上的 AI WorkDeck 更新到最新版。 | Update AI WorkDeck on your computer to the latest version. |
| `assistants.relayBusy` | 电脑正忙，稍后再试。 | Your computer is busy. Try again in a moment. |
| `assistants.gone` | 这个助理在电脑上已被删除。 | This assistant was deleted on your computer. |
| `assistants.loadFailed` | 没有加载出来 | Couldn't load |
| `assistants.saveFailed` | 没有存上，请再试一次。 | That wasn't saved. Please try again. |
| `assistants.tab.chat` | 对话 | Chat |
| `assistants.tab.tasks` | 交办 | Instructions |
| `assistants.tab.decisions` | 待你决定 | Needs you |
| `assistants.chat.placeholder` | 输入消息 | Write a message |
| `assistants.chat.opener.dates` | 这周我有哪些要盯的日期？ | What dates do I need to watch this week? |
| `assistants.chat.opener.newFiles` | 帮我看看“{name}”新进的材料 | Look at what just came in on “{name}” |
| `assistants.chat.opener.standing` | 以后对方每发来材料，先帮我列要点 | Whenever the other side sends something, list the key points for me first |
| `assistants.chat.working` | 正在回答… | Answering… |
| `assistants.chat.stop` | 停止 | Stop |
| `assistants.chat.stopped` | 已停止 | Stopped |
| `assistants.chat.confirmed` | 已确认 | Confirmed |
| `assistants.chat.cancelled` | 已取消 | Cancelled |
| `assistants.chat.busy` | 它还在回答，请稍等。 | Still answering. One moment. |
| `assistants.chat.truncated` | 完整内容请在电脑上看。 | See the full answer on your computer. |
| `assistants.table.more` | 还有 {count} 行，请在电脑上看。 | Rows not shown: {count}. See them on your computer. |
| `assistants.chat.earlier` | 更早的对话请在电脑上看。 | See earlier messages on your computer. |
| `assistants.chat.noBalance` | AI 额度已用完，请在电脑上充值后再试。 | AI credit has run out. Top up on your computer and try again. |
| `assistants.chat.signedOut` | 电脑上的账户已退出登录。 | The account on your computer is signed out. |
| `assistants.tasks.empty` | 在电脑上或在对话里告诉它“以后每次……”，就会出现在这里。 | Tell it “from now on, whenever…” on your computer or in the chat, and it will show up here. |
| `assistants.tasks.waiting` | 等待中 | Waiting |
| `assistants.tasks.done` | 已完成 | Completed |
| `assistants.trigger.newFile` | 有新文件时 | When a new file arrives |
| `assistants.trigger.daily` | 每天 {time} | Every day at {time} |
| `assistants.trigger.weekly.1` | 每周一 {time} | Every Monday at {time} |
| `assistants.trigger.weekly.2` | 每周二 {time} | Every Tuesday at {time} |
| `assistants.trigger.weekly.3` | 每周三 {time} | Every Wednesday at {time} |
| `assistants.trigger.weekly.4` | 每周四 {time} | Every Thursday at {time} |
| `assistants.trigger.weekly.5` | 每周五 {time} | Every Friday at {time} |
| `assistants.trigger.weekly.6` | 每周六 {time} | Every Saturday at {time} |
| `assistants.trigger.weekly.7` | 每周日 {time} | Every Sunday at {time} |
| `assistants.trigger.labeled` | {date}（{label}） | {date} ({label}) |
| `assistants.trigger.onDay` | {date}当天 | On {date} |
| `assistants.trigger.dayBefore` | {date}前 1 天 | 1 day before {date} |
| `assistants.trigger.daysBefore` | {date}前 {days} 天 | {days} days before {date} |
| `assistants.trigger.computerTime` | {trigger}（电脑上的时间） | {trigger} (time on your computer) |
| `assistants.month.spent` | 本月 {spent} / {cap} | This month {spent} / {cap} |
| `assistants.month.about` | 本月约 {spent} / {cap} | This month about {spent} / {cap} |
| `assistants.month.settling` | 本月结算中 / {cap} | This month settling / {cap} |
| `assistants.month.cap` | 每月上限 {cap} | Monthly cap {cap} |
| `assistants.state.lastFailed` | 上次没有完成 | Last run didn't finish |
| `assistants.state.paused` | 已暂停 | Paused |
| `assistants.state.pausedCap` | 已暂停：本月上限已到 | Paused: monthly limit reached |
| `assistants.state.pausedCapLow` | 已暂停：本月剩余额度不够再跑一次 | Paused: too little of this month's limit is left for another run |
| `assistants.state.pausedBalance` | 已暂停：AI 额度已用完 | Paused: AI credit has run out |
| `assistants.state.pausedSignIn` | 已暂停：需要在电脑上登录 | Paused: sign in on your computer |
| `assistants.state.pausedCost` | 已暂停：费用暂未确认 | Paused: cost not confirmed yet |
| `assistants.state.pausedModel` | 已暂停：所用模型已不可用 | Paused: its model is no longer available |
| `assistants.state.pausedAccess` | 已暂停：没有这个案件的权限 | Paused: no access to this matter |
| `assistants.state.pausedError` | 已暂停：出了问题 | Paused: something went wrong |
| `assistants.decisions.empty` | 没有要你决定的事 | Nothing needs you |
| `assistants.entry.did` | 做了什么 | What it did |
| `assistants.entry.needs` | 需要你决定什么 | What you need to decide |
| `assistants.entry.remarks` | 助理说明 | Assistant's notes |
| `assistants.entry.draft` | 草稿 | Draft |
| `assistants.entry.draftOnDesktop` | 在电脑上打开 | Open it on your computer |
| `assistants.entry.cost` | 花费 | Cost |
| `assistants.entry.finished` | 完成时间 | Finished |
| `assistants.entry.failed` | 没有完成 | Didn't finish |
| `assistants.entry.accept` | 接受 | Accept |
| `assistants.entry.ignore` | 忽略 | Ignore |
| `assistants.entry.undo` | 撤销 | Undo |
| `assistants.entry.accepted` | 已接受 | Accepted |
| `assistants.entry.ignored` | 已忽略 | Ignored |
| `assistants.entry.acceptDraft` | 接受这份草稿？ | Accept this draft? |
| `assistants.entry.acceptDraftNote` | 草稿会保存在电脑的“AI 助手文件/交办”，接受后不能撤销。 | The draft is kept on your computer in AI Assistant Files / Standing instructions. You can't undo this. |
| `assistants.entry.markDone` | 标为已处理？ | Mark as handled? |
| `assistants.entry.markDoneNote` | 之后不能撤销。 | You can't undo this. |
| `assistants.entry.openOnDesktop` | 请在电脑上查看修改 | Review the changes on your computer |
| `assistants.cost.about` | 约 {amount} | About {amount} |
| `assistants.cost.settling` | 结算中 | Settling |
| `assistants.cost.unknown` | 费用未知 | Cost unknown |
| `assistants.cost.notBilled` | 不经 AI WorkDeck 计费 | Not billed by AI WorkDeck |

## 3. 每个屏幕用哪些键

### 列表（「助理」页）
- 标题是 `assistants.title`，iOS 与 Android 的底部标签名是 `assistants.tab`：320 宽、四个标签时每格 76，长语种用短词。标签名不随列表开关变化。小程序与鸿蒙的标签不变。
- 行：头像、名字、待决定数。待决定数只显示数字，无障碍名用 `assistants.pendingCount`。0 与 null 都不显示数字；null 表示不知道，加减时仍是不知道。
- 标签角标 = `pendingTotal`；null 或 0 不显示。离线时，本进程已经取到过列表就置灰显示，不显示任何待决定数；没有取到过就只显示那一句话。
- 状态句：`assistants.offline`、`assistants.noDesktop`、`assistants.updateDesktop`、`assistants.loadFailed` + `project.retry`。
- 电脑版本太旧或没有电脑时只显示那一句话，不显示之前的列表；助理页的交办与待你决定同样。
- 助理在电脑上被删除：回到列表并刷新，列表上方显示一次 `assistants.gone`，打开别的内容或离开标签后消失。
- 末尾一行原云端个人助理始终可用，不随上面的状态置灰。这一行与点进去的页标题都是 `assistants.personal`。

### 助理页
- 顶部是助理名字；分页 `assistants.tab.chat`、`assistants.tab.tasks`、`assistants.tab.decisions`（后面跟数字，无障碍名同列表）。

### 对话
- 输入框 `assistants.chat.placeholder`；停止 `assistants.chat.stop`，正在回答时占发送按钮的位置；新对话 `personal.newChat`。
- 空对话两句开场：`assistants.chat.opener.dates`，加 `assistants.chat.opener.newFiles`（`{name}` 取列表里这个助理的 `recentMatterName`）。它为空时第二句改用 `assistants.chat.opener.standing`。
- 进行中一行：有 `activity` 就原样显示，没有就用 `assistants.chat.working`。
- `running=true` 时不能再发。「正在回答」只在进行中那一行说，输入框占位始终是 `assistants.chat.placeholder`；`assistants.chat.busy` 只用于发送被电脑拒绝。
- 最近一轮没成（`failure != null`）：在对话末尾显示原因，见 4.6；发出下一条消息后消失。
- 页面可见时：打开、回到「对话」分页、回到前台都立刻取一次；有在跑的轮次每 2 秒取一次，没有时每 15 秒取一次，别处发进来的消息由此出现。没有在跑的轮次、没有问题在等、也没有未送达的消息时，`after` 是最后一条消息；其余时候是用户的最后一条消息。同一时间只有一个请求。
- 被停止或没有完成、但已经有部分正文的回答：正文照常显示，复制图标与 `personal.aiGenerated` 照样要有，下面另起一行灰色 `assistants.chat.stopped` 或 `assistants.entry.failed`。完全没有正文时只有那一行，见 4.7。
- 等用户作答以 `question != null` 判断，这时 `running` 一定是 `false`，输入框照常可用。点选项被收下后立刻算正在回答：输入框停用，显示进行中一行；电脑一时还没开始也保持约 10 秒，之后到 `running=false` 为止。取一次历史失败不会收起问题卡。
- 问题卡只描边、不填底色，免得与用户的气泡混淆。问题与选项文字都来自服务端。等待时问题只在卡上；答完以后，原来那条消息的正文会带上问题，所以 `after` 要停在问题之前的最后一条用户消息。
- 答完之后卡片留在原处：选项换成一行所选结果，`approve` 是 `assistants.chat.confirmed`，`cancel` 是 `assistants.chat.cancelled`，其余是选项原文。历史里带着这个问题的消息到了以后，卡片就代表那一段，消息里不再重复问题；问题前面的正文照常显示。到了新消息却对不上这个问题，就以历史为准，收起卡片。进程重开后按普通消息显示。
- 「新对话」：下一条消息不带 `conversationId`，电脑就新开一段，回执里给新编号。取历史时不带 `conversationId` 则是最近一段，所以选了「新对话」、还没发出第一条之前不取历史。只有用户点了「新对话」才算；原本就没有对话（`conversationId: null`）时照常每 15 秒取，电脑上新开的对话由此出现。
- 被截断的消息，正文紧下方一行 `assistants.chat.truncated`，在复制与 AI 标识之前。
- `truncated=true`（云端略去了更早的消息）：最上面一行 `assistants.chat.earlier`。它以完整的一次读取为准；带 `after` 的读取不带这个键，不表示已经没有更早的。
- 回答里的 Markdown 见第 7 节。
- 停止时电脑说没有可停的：先取一次历史，仍在回答才提示没成。

### 交办（只读）
- 分组依次为 `firm.inbox.inProgress`、`assistants.tasks.waiting`、`assistants.tasks.done`，空组不显示。规则与桌面一致：`state=COMPLETED` → 已完成；否则最近一次运行是 `QUEUED` / `RUNNING` → 进行中；其余（含暂停）→ 等待中。
- 每行最多三行：标题；「案件 · 触发」（4.2）；有问题写问题（4.4），否则写本月花费（4.3）。已完成的没有第三行。电脑设了精简模式时，`instruction`、`projectName`、`spentMonth`、`capCents`、`trigger.targetLabel` 都是 null：第二行只剩触发，没有第三行，不留空行；助理的 `recentMatterName`、`monthSpent` 也是 null。整页为空用 `assistants.tasks.empty`。
- 触发句里的钟点是电脑上定的，照原样写，不换算、不写时区。手机到时候的钟点与它不同，就在触发句后面、同一行、同一灰度写明「（电脑上的时间）」（`assistants.trigger.computerTime`），见 4.8。放不下时标注整体换到下一行，不从中间断开：里面的空格换成不断行空格，中日韩泰文字之间加 U+2060，读屏时去掉。

### 待你决定
- 列表空态 `assistants.decisions.empty`。失败的行标 `assistants.entry.failed`。
- 详情小标题：`assistants.entry.did`、`assistants.entry.needs`、`assistants.entry.remarks`、`assistants.entry.draft`、`assistants.entry.cost`、`assistants.entry.finished`；没有内容的段整段不出现。草稿只写文件名，后面跟 `assistants.entry.draftOnDesktop`，不能点。失败时显示 `assistants.entry.failed` 与服务端的 `failure.message`；`failure.message` 以标题开头时，用它作大标题，下面不再重复。
- 页标题：待决定时是 `assistants.tab.decisions`，决定之后是助理名字。
- 按钮规则见 4.5。忽略与接受并排，接受在行尾一侧。一条的决定在途时只停用它自己的按钮，其余的照常可以决定；全部有回音之前，列表与数字不取服务端的旧值。接受前确认一次：有 `outputFile` 时 `assistants.entry.acceptDraft` / `.acceptDraftNote`，没有时 `assistants.entry.markDone` / `.markDoneNote`，按钮 `assistants.entry.accept` / `common.cancel`。忽略不确认，忽略后原位显示 `assistants.entry.ignored` 与 `assistants.entry.undo`。
- 操作失败：只回滚这一条，提示 `assistants.saveFailed`（电脑正忙时是 `assistants.relayBusy`），再取一次详情；电脑其实已经收下（读回的决定等于所请求的）就照收下处理，不再提示。回包是电脑不在线时，显示 `assistants.offline` 那一句，不显示 `assistants.saveFailed`。

## 4. 状态与 code 对应

### 4.0 哪一台电脑
助理编号与回报编号只在一台电脑上唯一。列表回包里的 `deviceId` 记在每个助理上，之后关于它的每个请求都带上：`GET` 放查询参数，`POST` 放请求体。列表请求带上次成功回应的那台（只在内存里）；第一次没有可带的，由服务端选。带上后那台不在线、版本太旧或已不属于这个账户，就再不带地问一次：另一台能用就换成它，都不能用时说的仍是原来那台（原来那台已不属于这个账户时，说后一次的结果）。列表回包只写一台的 `deviceId`，没有设备清单。内存里的页面与记住的对话编号按「编号 + 电脑」区分；列表换成另一台电脑后，前一台的决定不改动它的数字。

### 4.1 服务端状态

| 服务端 | 界面 |
|---|---|
| `desktopStatus=ONLINE` | 正常 |
| `desktopStatus=OFFLINE`、`TIMEOUT` | `assistants.offline`；已有的内容置灰，对话输入框停用 |
| `desktopStatus=NO_DESKTOP` | `assistants.noDesktop` |
| `desktopStatus=UPDATE_REQUIRED` | `assistants.updateDesktop`。只在电脑来取过请求、却不认识时出现；一直没来取是 `TIMEOUT` |
| `code=1, kind=ASSISTANTS_DISABLED`，或 HTTP 404 | 整个列表不出现，「助理」页退回现在的样子 |
| `code=1, kind=ASSISTANT_BUSY` | `assistants.chat.busy` |
| `code=1, kind=RATE_LIMITED` | `error.rateLimited` |
| `code=1, kind=RELAY_BUSY` | 2 秒后用同样的参数自动再问一次；还是忙才显示 `assistants.relayBusy`。已显示的内容与数字不变 |
| `code=1, kind=NO_BALANCE`、`NOT_SIGNED_IN`（发送、作答） | 没发出去，原因 `assistants.chat.noBalance`、`assistants.chat.signedOut` |
| 发送回执 `accepted=false, kind=REQUEST_REUSED` | 换一个 `requestId` 自动再发一次；还不行显示 `personal.notSent` |
| `code=1, kind=ASSISTANT_GONE` | 回到列表并刷新，`assistants.gone` |
| `code=4010`，或 HTTP 401 | 退出登录，回到登录页，不显示「重试」 |
| 其它失败 | 读取：`assistants.loadFailed`；决定：`assistants.saveFailed`；发送与作答：`personal.notSent` |

消息已被收下、却一分钟都没出现在对话里：显示 `personal.notSent`，可用同一个 `requestId` 重发。选项的 id 是 `approve` / `cancel` 时才是真的确认卡；手机不按选项的 id 或文字区分对待，点了哪个就把哪个的 id 发回去。

分支只看 `kind` 与 `desktopStatus`，不匹配 `message` 的措辞。失败的回包没有 `data` 键；三条收件箱路由成功时没有 `message` 键。两端对缺键与 null 一视同仁。

### 4.2 触发

| `trigger` | 键 |
|---|---|
| `NEW_FILE` | `assistants.trigger.newFile` |
| `SCHEDULE` + `DAILY` | `assistants.trigger.daily` |
| `SCHEDULE` + `WEEKLY` | `assistants.trigger.weekly.<dayOfWeek>`，1 = 周一，7 = 周日 |
| `DATE_APPROACHING`，`leadDays` 为 0 / 1 / 更大 | `assistants.trigger.onDay` / `.dayBefore` / `.daysBefore` |

有 `targetLabel` 时，先用 `assistants.trigger.labeled` 拼出「日期（事项）」，再作为 `{date}` 填进上面三句。日期与时间按界面语言格式化；夹具 `params` 里是原始值，不是格式化后的文字。

### 4.3 花费
金额写法与 `fixtures/billing.json` 同一口径（符号 + 两位小数，不加千分位）。

| `spentMonth` | 键 |
|---|---|
| 缺失 | `assistants.month.cap` |
| `unknown=true` | `assistants.month.settling` |
| `pending` 或 `estimate` 为真 | `assistants.month.about` |
| 其余 | `assistants.month.spent` |

| 单次 `cost.state` | 显示 |
|---|---|
| `NONE` 或缺失 | 花费一段不出现 |
| `SETTLED` | 只写金额 |
| `ESTIMATE` | `assistants.cost.about` |
| `PENDING` | `assistants.cost.settling` |
| `UNKNOWN` | `assistants.cost.unknown` |
| `NOT_BILLED` | `assistants.cost.notBilled` |

### 4.4 交办的问题（代替本月花费，从上往下取第一个命中的）

| 条件 | 键 |
|---|---|
| 已完成、进行中 | 不显示，分组标题已经说了 |
| `PAUSED` + `CAP` | `assistants.state.pausedCap` |
| `PAUSED` + `CAP_LOW` | `assistants.state.pausedCapLow` |
| `PAUSED` + `NO_BALANCE` | `assistants.state.pausedBalance` |
| `PAUSED` + `NOT_SIGNED_IN` | `assistants.state.pausedSignIn` |
| `PAUSED` + `COST_UNKNOWN` | `assistants.state.pausedCost` |
| `PAUSED` + `MODEL_GONE` | `assistants.state.pausedModel` |
| `PAUSED` + `NO_ACCESS` | `assistants.state.pausedAccess` |
| `PAUSED` + `ERROR` | `assistants.state.pausedError` |
| `PAUSED` + `USER` 或不认识的原因 | `assistants.state.paused` |
| 最近一次运行 `FAILED` | `assistants.state.lastFailed` |

### 4.5 待你决定的按钮

「要在电脑上看」= `revisionProposal` 非空。不看 `outputMode`：设成提修订的交办，这一次也可能只写了草稿。

| 回报 | 按钮 |
|---|---|
| 待决定、成功 | `assistants.entry.accept`、`assistants.entry.ignore` |
| 待决定、要在电脑上看 | 接受停用，旁边写 `assistants.entry.openOnDesktop`；忽略可用 |
| 待决定、失败 | 只有忽略（与桌面一致；重试本期不做） |
| 已接受 | `assistants.entry.accepted`，没有按钮 |
| 已忽略、成功 | `assistants.entry.ignored` + 撤销 |
| 已忽略、失败或要在电脑上看 | 只有 `assistants.entry.ignored`：修订建议忽略后即被删除，服务端不允许撤销 |

`revisionProposal` 只有 `editCount` 与 `fileName`（可空）。忽略之后它仍然非空，所以不会出现「撤销」。

### 4.6 最近一轮没成的原因

`CHAT_HISTORY` 的 `failure: { kind, message }`，可空。正在回答、有未发出的消息或有问题等用户时不显示。同一句 `message` 也在最后一条助理消息的末尾，只显示一处：从那条消息里去掉它，去掉后没有正文的整条不显示。

| `failure.kind` | 显示 |
|---|---|
| `NO_BALANCE` | `assistants.chat.noBalance` |
| `NOT_SIGNED_IN` | `assistants.chat.signedOut` |
| 其它 | 服务端的 `message`；为空用 `assistants.entry.failed` |

### 4.7 断在半路的回答

只有完全没有正文时，才没有复制图标与 `personal.aiGenerated`。

| 条件 | 最后另起一行 |
|---|---|
| 消息的 `stopped=true` | `assistants.chat.stopped` |
| 没有 `stopped` 键，`[已中断]`、`[已中斷]`、`[Interrupted]` 是全文或独占最后一行 | `assistants.chat.stopped` |
| `[生成出错，已中断]`、`[生成出錯，已中斷]`、`[Generation error, interrupted]` 是全文或独占最后一行 | `assistants.entry.failed`；最后一轮带 `failure` 时只显示 4.6 的原因 |

这些标记是电脑落库时写在末尾的（前面空一行，或者整条只有它），不显示出来。跟在一句话后面的是回答引用的文字，原样显示；`stopped=false` 时独占最后一行的 `[已中断]` 也原样显示：那是回答自己引用的文字。`stopped` 是待服务端补的字段，`d87920c3e` 的接口里还没有；补上之前靠标记认。

### 4.8 时间
服务端发 UTC，以 `Z` 结尾（`2026-12-18T01:00:00Z`）；带偏移的（`Z`、`+08:00`）一律换成手机所在时区，日期也跟着换。旧桌面可能发本地无时区的写法（`2026-12-18T09:00:00` 或 `2026-12-18 09:00`），按原样显示。秒与小数可有可无。

纯日期（`targetDate`，如 `2027-01-15`）不是时刻，不做时区换算。

交办的钟点（`trigger.timeOfDay`，`HH:mm`）也不是时刻：它是电脑上的钟点，不带时区，照原样显示。要不要标明「（电脑上的时间）」，看 `nextFireAt` 换成手机时区后的钟点是否等于它：相等不标，不等才标，只写这一句，不换算出第二个时间。只有写出了钟点的触发句（每天、每周）才可能标；日期临近的句子里没有钟点，一律不标。`nextFireAt` 为空（已暂停、已完成）无从比较，不标；旧桌面不带时区的写法按原样读，结果就是相等。待你决定里的「完成时间」本来就是手机时区的时刻，不标。

列表按服务端给的顺序显示，手机不按时间重排；以后若要排，按解析后的时刻比，不比字符串（三种写法混在一起时字典序会错）。

## 5. 头像色调

`avatar` 是 `"<tone>:<字>"`。色调不认识时用 `pine`；没有字时取名字的首字并转大写。浅色用 `T.AvL.<tone>Bg` / `<tone>Fg`，深色用 `T.AvD`。取值全部是 `design/tokens/awd-palette.json` 的角色：

| 色调 | 背景 | 字 |
|---|---|---|
| pine | accent-soft | accent-text |
| slate | info-soft | info-text |
| sand | gold-soft | gold-text |
| plum | danger-soft | danger-text |
| ink | surface-3 | text |

plum 与桌面不同：桌面取自图片文件类型的紫色，手机设计参考禁用紫色、调色板里也没有梅紫，所以用同族最近的暗红。

## 6. 夹具

一个文件，每段是一组用例：`json` 是服务端回包原样，`expect` 是界面该算出的结果。`list` 的 `known` 指向本进程先前成功的那条用例（在内存里，不是磁盘缓存）。`tasks` 的 `state` 与 `month` 最多一个非空，就是第三行。形状由 `contract/schema/assistants.schema.json` 校验。

| 段 | 用例 |
|---|---|
| `list` | `online-three`、`online-pending-unknown`、`minimal`、`offline-known`、`timeout-known`、`offline-unknown`、`no-desktop`、`desktop-outdated`、`desktop-outdated-known`、`disabled`、`route-missing`、`server-error`、`relay-busy` |
| `tasks` | `three-groups`、`minimal`、`empty`、`offline` |
| `inbox` | `pending`、`mixed-time-notations`、`empty`、`offline` |
| `entry` | `success-draft`、`failed`、`failed-other-reason`、`revision-proposal`、`accepted`、`ignored`、`ignored-revision`、`ignored-failed` |
| `decision` | `accept`、`ignore`、`undo-ignore`、`rejected`、`relay-busy`、`desktop-offline` |
| `chat` | `empty`、`running-with-activity`、`running-no-activity`、`question-confirm`、`question-options`、`finished-multi-turn`、`incremental-after`、`truncated`、`earlier-left-out`、`offline`、`failed-no-balance`、`failed-not-signed-in`、`failed-other`、`failed-after-partial-answer`、`failed-no-message`、`assistant-gone`、`relay-busy`、`stopped-before-any-text`、`stopped-after-partial-answer`、`mark-quoted-in-the-last-sentence`、`broken-mark-quoted-in-the-last-sentence`、`stopped-said-by-the-server`、`stopped-said-by-the-server-with-marker`、`not-stopped-only-quoted`、`stopped-earlier-in-the-conversation`、`broken-off`、`broken-off-with-a-reason` |
| `send` | `accepted`、`accepted-new-conversation`、`busy`、`rate-limited`、`relay-busy`、`no-balance`、`not-signed-in`、`request-reused`、`desktop-offline`、`refused`、`network-error` |
| `answer` | `accepted`、`not-accepted` |
| `stop` | `stopped`、`nothing-to-stop` |
| `triggerClock` | 触发、`nextFireAt` 与手机时区 `phoneZone`，`expect` 是要不要标明电脑上的时间（含半小时时区、夏令时切换前后各一天、日期临近一律不标） |
| `times` | UTC、带偏移与不带时区的时间（含跨日、半小时时区、夏令时切换），`expect` 是手机所在时区 `phoneZone` 里显示的日期与时分 |

- `chat.expect.ended`：断在半路的回答与它下面那一行的键；不写等于没有。
- `chat.expect.composer`：`enabled` 可发；`busy` 正在回答，停用并可停止；`disabled` 电脑不在线。
- `send.expect.keepRequestId=true`：重发时沿用同一个 `requestId`。`httpStatus: 0` 表示没连上。
- 消息编号是数字字符串，`after` 只收数字。确认卡的选项是 `approve` / `cancel`，普通提问是 `o1`、`o2`……
- `request` 是手机该发出的请求体；`conversationId: null` 表示不带这个键。
- 回包与请求体逐条符合 `contract/api/mobile-v1.yaml`（服务端 `d87920c3e`），只有消息上的 `stopped` 例外（4.7）。`relay-busy` 与 `request-reused` 的 `expect` 是自动再试一次、得到同样回包之后的结果。

## 7. 回答里的 Markdown

两端各自解析，规则相同，用 `contract/fixtures/markdown.json` 对拍：`expect` 是得到的块，`plain` 是复制出去的文字。只用于电脑上的助理；手机个人助理仍只认行内样式、标题与圆点。

| 写法 | 显示 |
|---|---|
| 表格 | 不画成表格。每行一段，段内逐列「**列名**：值」，段与段之间留白；空格子不出现，没有列名的只写值。列名以中日文字或全角符号结尾用「：」，其余用「: 」。最多画 60 行，再多就在后面写一行 `assistants.table.more`；复制出去的仍是全部 |
| 标题 | 加粗，字号不变 |
| 列表 | 圆点或原来的编号；缩进多两格就是下一层，最多三层 |
| 引用 | 前面一条竖线，文字用次要色；最多三层，再往里原样显示 |
| 代码块 | 等宽，整行保留、可横向滚动，任何语言都从左往右 |
| 行内代码 | 浅底；不含中日韩文字时等宽 |
| 链接 | 显示文字；只有 `http`、`https` 能点，其余只留文字。图片不加载，显示它的说明 |
| 分隔线 | 一条细线 |
| 没有收尾的标记 | 原样显示 |

上限（`stress` 一段用例，两端都不得崩溃或超时）：样式最多套 8 层；一行超过 5000 字不找样式；一条消息超过 40000 字或 400 块，后面的合成一段纯文字。解析结果按消息记住，文字不变就不重新解析。
