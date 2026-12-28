#!/usr/bin/env node
// contract/tools/check.mjs — 契约校验。① 清单 sha ② 引用闭合 ③ 数据文件 schema ④ 夹具 schema + 与迁移表一致 ⑤ 生成物未过期 ⑥ API 副本未漂 ⑦ 无内联文案
// 另有一条只提示不报错的：夹具里还没有任何一端消费的段（runChecks 的 notes，CLI 打 ℹ）
// 用法：node contract/tools/check.mjs [--root DIR] [--quick]   （--quick 跳过 ⑦）
import { readFileSync, existsSync, readdirSync } from 'node:fs'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import Ajv2020 from 'ajv/dist/2020.js'
import { missingListings } from './brand-store.mjs'
import { loadContract, manifestFor, DATA_FILES, outputs, sha256 } from './lib.mjs'

const FIXTURES = ['tally', 'transitions', 'status-merge', 'restore', 'delete-warning', 'billing', 'desktop-copy', 'personal-name', 'assistants', 'markdown']

function evalGuard(guard, attempts, state, problems) {
  if (!guard) return true
  if (guard === 'attempts <= maxAutoRetries') return attempts <= state.maxAutoRetries
  problems?.push(`迁移表里有未知 guard「${guard}」：校验器认不出，四端也实现不了`)
  return false
}

/** 参考实现：只在校验器里用，四端各自手写同语义的函数并用夹具对拍 */
export function referenceNext(state, from, event, attempts, problems) {
  const rules = state.transitions.filter((t) => t.from === from && t.event === event)
  if (rules.length === 0) return null
  for (const r of rules) if (evalGuard(r.guard, attempts, state, problems)) return r.to
  return from
}

function checkManifest(c, problems) {
  const expected = manifestFor(c.root, c.manifest.version)
  for (const f of DATA_FILES) {
    if (c.manifest.files[f] !== expected.files[f]) problems.push(`contract.json 里 ${f} 的 sha 过期：改了数据没跑 gen`)
  }
  if (
    c.manifest.files['strings.json'] === expected.files['strings.json'] &&
    Object.keys(c.localeFiles ?? {}).length > 0 &&
    JSON.stringify(c.strings) !== JSON.stringify(c.stringsJson)
  ) {
    problems.push('contract/strings/*.json 与 contract/strings.json 不同步：改了数据没跑 gen')
  }
}

/** ② 引用闭合：状态机里的每个名字都必须能在状态表 / 文案词典 / 令牌表里落地 */
function checkReferences(c, problems) {
  const s = c.state
  const states = new Set(s.states)
  const key = (k, where) => {
    if (!c.strings[k]) problems.push(`${where} 指向的文案键 ${k} 不在 strings.json 里`)
  }

  for (const [alias, to] of Object.entries(s.aliases ?? {})) {
    if (!states.has(to)) problems.push(`别名 ${alias} 指向未知状态 ${to}`)
  }

  const phaseOf = new Map()
  for (const [phase, p] of Object.entries(s.phases ?? {})) {
    for (const st of p.states ?? []) {
      if (!states.has(st)) problems.push(`桶 ${phase} 含未知状态 ${st}`)
      if (phaseOf.has(st)) problems.push(`状态 ${st} 同时属于桶 ${phaseOf.get(st)} 与 ${phase}：每个状态只能属一个桶`)
      else phaseOf.set(st, phase)
    }
    key(p.label, `桶 ${phase} 的 label`)
    const [grp, name] = String(p.dot ?? '').split('.')
    if (!c.tokens[grp]?.[name]) problems.push(`桶 ${phase} 的点色令牌 ${p.dot} 不在 tokens.json 里`)
  }
  for (const st of s.states) if (!phaseOf.has(st)) problems.push(`状态 ${st} 不属于任何桶`)

  const [fgrp, fname] = String(s.failedDot ?? '').split('.')
  if (!c.tokens[fgrp]?.[fname]) problems.push(`failedDot 令牌 ${s.failedDot} 不在 tokens.json 里`)

  for (const st of s.states) {
    key(s.stateText?.[st], `stateText[${st}]`)
    key(s.stateDetail?.[st], `stateDetail[${st}]`)
    key(s.whereItIs?.[st], `whereItIs[${st}]`)
  }
  for (const [level, k] of Object.entries(s.deleteWarning?.keys ?? {})) key(k, `deleteWarning.keys.${level}`)
  for (const [cap, v] of Object.entries(c.caps.capabilities ?? {})) {
    if (v.degradedNotice) key(v.degradedNotice, `capabilities.${cap}.degradedNotice`)
  }

  if (s.maxAutoRetries !== (s.retryDelaysMs ?? []).length) {
    problems.push(`maxAutoRetries=${s.maxAutoRetries} 与 retryDelaysMs 的长度 ${(s.retryDelaysMs ?? []).length} 对不上`)
  }

  const events = new Set(s.events ?? [])
  for (const t of s.transitions ?? []) {
    if (!states.has(t.from)) problems.push(`迁移 ${t.from}+${t.event} 的起点是未知状态 ${t.from}`)
    if (!states.has(t.to)) problems.push(`迁移 ${t.from}+${t.event} 的终点是未知状态 ${t.to}`)
    if (!events.has(t.event)) problems.push(`迁移 ${t.from}+${t.event} 的事件不在 events 里`)
  }
}

/**
 * ③ 数据文件的形状校验。以前 capabilities.json 一个字都没人校验：把 "android" 打成 "andriod"，
 * 生成的安卓能力开关会变成字符串 "undefined"，而 check.mjs 全绿退出码 0（dev-board#425 复审实测）。
 */
function checkDataSchemas(c, problems) {
  const ajv = new Ajv2020({ allErrors: true })
  for (const [file, data] of [['capabilities', c.caps]]) {
    const schema = JSON.parse(readFileSync(join(c.root, 'contract', 'schema', `${file}.schema.json`), 'utf8'))
    const validate = ajv.compile(schema)
    if (!validate(data)) {
      for (const e of validate.errors) problems.push(`${file}.json 不合 schema：${e.instancePath || '/'} ${e.message}`)
    }
  }
}

const CURRENCY_SYMBOL = { CNY: '¥', USD: '$' }

/**
 * 参考实现：金额展示口径（唯一来源是 contract/schema/billing.schema.json 的说明段）——
 * 符号按 currency 取 + 固定两位小数、**无千分位**、**不跟设备 locale**。
 * 只在校验器里用；三端各自手写同语义的函数，拿夹具的 display 对拍（dev-board#425 二轮复审 N7）。
 */
export function referenceMoneyDisplay(cents, currency) {
  const symbol = CURRENCY_SYMBOL[currency]
  if (!symbol || !Number.isInteger(cents)) return null
  const abs = Math.abs(cents)
  return `${symbol}${cents < 0 ? '-' : ''}${Math.trunc(abs / 100)}.${String(abs % 100).padStart(2, '0')}`
}

/** 参考实现：下载报价（billing.schema.json 说明段「下载报价」）。返回 {amount, below}；价钱不合法 → null。 */
export function referenceQuoteAmount(json, currency) {
  const cents = json?.exactCents ?? json?.credits
  if (!CURRENCY_SYMBOL[currency] || typeof cents !== 'number' || !(cents >= 0 && cents <= 1e11)) return null
  if (cents > 0 && cents < 1) return { amount: referenceMoneyDisplay(1, currency), below: true }
  const tenths = Math.round(cents * 10)
  if (cents < 10 && tenths % 10 !== 0) return { amount: `${CURRENCY_SYMBOL[currency]}${(tenths / 1000).toFixed(3)}`, below: false }
  return { amount: referenceMoneyDisplay(Math.round(cents), currency), below: false }
}

/**
 * billing 夹具的额外约束（schema 表达不了的四条）：
 * ① 八个 kind 一个不缺——少一个就意味着有一类服务端失败没有任何一端对过；
 * ② expect 就是 json 的解码结果，缺席的键解成 null，夹具不能自说自话；
 * ③ balance 的 display 由参考实现复算，夹具同样不能自说自话；
 * ④ quote 的 amount / below 同样由参考实现复算。
 */
function checkBillingFixture(c, problems) {
  const schema = JSON.parse(readFileSync(join(c.root, 'contract', 'schema', 'billing.schema.json'), 'utf8'))
  const data = JSON.parse(readFileSync(join(c.root, 'contract', 'fixtures', 'billing.json'), 'utf8'))
  const cases = Array.isArray(data.envelope) ? data.envelope : []
  const seen = new Set(cases.map((k) => k.json?.kind).filter(Boolean))
  for (const kind of schema.$defs.kind.enum) {
    if (!seen.has(kind)) problems.push(`fixtures/billing.json 的 envelope 没有 kind=${kind} 的用例：四端就没有这一类失败可对`)
  }
  for (const k of cases) {
    for (const f of ['code', 'message', 'kind', 'outTradeNo']) {
      const want = k.json?.[f] ?? null
      if ((k.expect?.[f] ?? null) !== want) {
        problems.push(`fixtures/billing.json：「${k.name}」的 expect.${f} 应是 ${JSON.stringify(want)}（json 里没这个键就是 null）`)
      }
    }
  }
  for (const k of Array.isArray(data.balance) ? data.balance : []) {
    const want = referenceMoneyDisplay(k.json?.balanceCents, k.json?.currency)
    if (want === null) {
      problems.push(`fixtures/billing.json：「${k.name}」的 currency=${JSON.stringify(k.json?.currency)} 还没有约定符号——先在 billing.schema.json 的展示口径里补这一种币种，再改各端`)
    } else if (k.display !== want) {
      problems.push(`fixtures/billing.json：「${k.name}」的 display 应是 ${JSON.stringify(want)}（符号按 currency 取 + 两位小数、无千分位、不跟设备 locale），夹具写的是 ${JSON.stringify(k.display)}`)
    }
  }
  for (const k of Array.isArray(data.quote) ? data.quote : []) {
    const want = referenceQuoteAmount(k.json, k.currency) ?? { amount: null, below: false }
    if (k.amount !== want.amount || k.below !== want.below) {
      problems.push(`fixtures/billing.json：「${k.name}」的 amount / below 应是 ${JSON.stringify(want)}，夹具写的是 ${JSON.stringify({ amount: k.amount, below: k.below })}`)
    }
  }
}

/**
 * 夹具里**还没有任何一端适配测试消费**的段。不报错（本期没有消费方是有意的），但要留一条明确记号：
 * 没人消费的段等于没有约束力——第二期做充值界面时把 present=redirect 的 codeUrl 解成空串，
 * 契约层照样拦不住（dev-board#425 二轮复审 N3）。补了适配测试就把端名填进来。
 */
const FIXTURE_CONSUMERS = {
  billing: {
    balance: ['ios', 'miniprogram', 'android'], envelope: ['ios', 'miniprogram', 'android'],
    // 小程序虚拟支付（dev-board#427）起，recharge / status 两段由 tests/contract.test.ts 走
    // 生产解码路径消费（readEnvelope + decodeRechargeOrder / decodeRechargeStatus）；
    // iOS 内购（dev-board#426）起同样由 ios/Tests/ContractFixturesTests 驱动
    // API.decodeRechargeOrder / API.decodeRechargeStatus（含 present=native 与 appAccountToken）
    // 安卓微信 APP 支付（dev-board#428）起，android WxPayRechargeTest 经真实 Backend 解码路径消费（含 present=app）
    recharge: ['miniprogram', 'ios', 'android'], status: ['miniprogram', 'ios', 'android'],
    quote: ['miniprogram', 'ios', 'android', 'harmony'],
  },
}
function checkFixtureConsumers(c, notes) {
  for (const [file, sections] of Object.entries(FIXTURE_CONSUMERS)) {
    const data = JSON.parse(readFileSync(join(c.root, 'contract', 'fixtures', `${file}.json`), 'utf8'))
    for (const section of Object.keys(data)) {
      if ((sections[section] ?? []).length === 0) {
        notes.push(`fixtures/${file}.json 的「${section}」段还没有任何一端的夹具适配测试消费——第二期做充值界面时补上（docs/specs/2026-09-04-mobile-recharge-design.md §8 第二期清单），补完把端名填进 check.mjs 的 FIXTURE_CONSUMERS`)
      }
    }
  }
}

function checkFixtures(c, problems) {
  const ajv = new Ajv2020({ allErrors: true })
  for (const name of FIXTURES) {
    const schema = JSON.parse(readFileSync(join(c.root, 'contract', 'schema', `${name}.schema.json`), 'utf8'))
    const data = JSON.parse(readFileSync(join(c.root, 'contract', 'fixtures', `${name}.json`), 'utf8'))
    const validate = ajv.compile(schema)
    if (!validate(data)) {
      for (const e of validate.errors) problems.push(`fixtures/${name}.json 不合 schema：${e.instancePath} ${e.message}`)
    }
  }
  // 迁移夹具的期望必须由迁移表推出，夹具不能自说自话
  const tr = JSON.parse(readFileSync(join(c.root, 'contract', 'fixtures', 'transitions.json'), 'utf8'))
  if (!Array.isArray(tr.cases)) problems.push('fixtures/transitions.json 没有 cases 数组')
  else for (const k of tr.cases) {
    const got = referenceNext(c.state, k.from, k.event, k.attempts, problems)
    if (got !== k.to) problems.push(`fixtures/transitions.json：${k.from}+${k.event}(attempts=${k.attempts}) 期望 ${k.to}，迁移表推出 ${got}`)
  }
  const rs = JSON.parse(readFileSync(join(c.root, 'contract', 'fixtures', 'restore.json'), 'utf8'))
  if (!Array.isArray(rs.cases)) problems.push('fixtures/restore.json 没有 cases 数组')
  else for (const k of rs.cases) {
    const got = referenceNext(c.state, k.state, 'app_launch', k.attempts, problems) ?? k.state
    if (got !== k.expect) problems.push(`fixtures/restore.json：${k.state}(attempts=${k.attempts}) 期望 ${k.expect}，迁移表推出 ${got}`)
  }
}

function checkGenerated(c, problems) {
  for (const [rel, content] of outputs(c)) {
    const abs = join(c.root, rel)
    if (!existsSync(abs)) { problems.push(`生成物缺失：${rel}（跑 node contract/tools/gen.mjs）`); continue }
    if (readFileSync(abs, 'utf8') !== content) problems.push(`生成物过期或被手改：${rel}（跑 node contract/tools/gen.mjs）`)
  }
}

function checkApiPin(c, problems) {
  const y = join(c.root, 'contract', 'api', 'mobile-v1.yaml')
  const p = join(c.root, 'contract', 'api', 'PINNED.json')
  if (!existsSync(y) || !existsSync(p)) { console.warn('⚠ contract/api 尚无副本，跳过 ④（服务端计划完成后跑 pull-api.mjs）'); return }
  const pinned = JSON.parse(readFileSync(p, 'utf8'))
  if (sha256(readFileSync(y, 'utf8')) !== pinned.sha256) problems.push('contract/api/mobile-v1.yaml 的 sha 与 PINNED.json 不一致：副本被手改，重跑 pull-api.mjs')
}

function walk(dir, exts, skip, out = []) {
  if (!existsSync(dir)) return out
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name)
    if (skip.some((s) => p.includes(s))) continue
    if (e.isDirectory()) walk(p, exts, skip, out)
    else if (exts.some((x) => e.name.endsWith(x))) out.push(p)
  }
  return out
}

const CJK = /\p{Script=Han}/u
/** 带占位的文案拆出的片段短于这个长度就不查了：太短，误报比漏报还烦 */
const MIN_SEGMENT = 3

/** 允许保留在源码里的少量非词典中文（截图/走查调试种子与内部不变式日志） */
const ALLOWED_CJK_FILE_SUFFIXES = [
  'ios/Sources/App/Screenshots.swift',
  'android/app/src/main/kotlin/com/aiworkdeck/mobile/ScreenshotMode.kt',
  'harmony/entry/src/main/ets/ScreenshotMode.ets',
]
const ALLOWED_CJK_LINE_PATTERNS = [
  // 电脑落库时写在中断回答末尾的标记（AgentOrchestrator 的 CANCEL_MARKER / ERROR_MARKER）：拿来认，不拿来显示
  /\b(STOP_MARKS|BROKEN_MARKS|stopMarks|brokenMarks) = /,
  /\b(?:albumLogger|logger)\.(?:warning|info)\s*\(/,
  /\b(?:preconditionFailure|DecodingError\.dataCorrupted|IOException)\s*\(/,
  /\berror\s*\(\s*"(?:未知|契约)/,
]

const CJK_ALLOWED_LOCALES = new Set(['zh-Hans', 'zh-Hant', 'ja'])
/** Characters that only exist in Simplified Chinese; none may appear in zh-Hant (Taiwan) strings. */
const SIMPLIFIED_ONLY = new Set('项专设档网络换关开录视频机览删户账号码处务请选择时间载传输证认应该发现为这们个来对说话让还进过动图页书签归显简单状态实际错误么会从与东买卖电读写门问题种类线级当将无预缩帮联确继续闭启双击头风声响计费订阅价钱额优惠区语体华罗马给张拥护标导战报场节样产业丢创办备复够块坏坚总惊惯戏扩扫拟挂据损摄乱亲亿仅仓伤侧债倾儿兑兴养册农冻减凭则别剂剧劝劳势医协卫厅压县参变叶叹吓员团园围圆圣坛垫壳夸夹夺奋奖妆妇妈娱孙学宁宝审宽宾寻寿尔尘尝层属岁岛币师帐带库庙废异弃弹径忆怀恋恶恼悦惧惨愤愿扬扰抚抢担拢拣拦挡挣挤挥搁搂搅摆摇摊撑敌数斋旧晒晓晕暂术杀杂权条杨杰极构枪柜栏树桥梦检楼欢欧毁毕气汇汉汤沟没泪泼泽洁洒浅测济浏浓涂涨渐温湾湿满滤滚灭灯灵灾炉点炼烂烟烦烧热爱爷牵犹狭独猎献环玛琐画畅疗盘础碍礼祸离积称稳穷窃竞笔粮紧纠红纤约纪纯纱纲纳纵纷纸纹练组细织终绍经绑结绕绘绝统绩绪维综绿缓编缘缴罚职聪肃肤胁胆胜脑舰艰艺苏苹荐荡荣药获营蓝虑虽补装规觉触讨训议讯讲许论访评识诉诊词译试诚询详诺课谁调谈谢谨贝负贡财责败货质贪贫购贯贴贵贷贸贺资赏赔赖赚赛赞赠赶趋跃践踪轨转轮软轻较辅辆辑辞边达迁迈运远违连迟适逊递逻遗邮邻释针钟钢钥钻铁银链销锁键镇镜长闪闲队阳阴阵阶陆险随隐难雾静顶顺须顾顿领颜飞饭饰馆驱驶验骤鱼鲜鸟鸡黄齐龙')
const TARGET_SCRIPT_RE = {
  'zh-Hant': /\p{Script=Han}/gu,
  ja: /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}]/gu,
  ko: /\p{Script=Hangul}/gu,
  th: /\p{Script=Thai}/gu,
  ru: /\p{Script=Cyrillic}/gu,
  el: /\p{Script=Greek}/gu,
  hi: /\p{Script=Devanagari}/gu,
  ar: /\p{Script=Arabic}/gu,
}

/**
 * A non-English string identical to English is almost always untranslated ("Cancel" in Japanese). Each such
 * pair must be listed in contract/strings-same-as-en.json (product names, borrowed words, known leftovers);
 * listed pairs that are no longer identical must be removed, so the list only shrinks (POLISH M24).
 */
function checkSameAsEnglish(c, problems) {
  const file = join(c.root, 'contract', 'strings-same-as-en.json')
  const allow = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')).allow ?? {} : {}
  const en = c.localeFiles?.en ?? {}
  const latin = (s) => /[A-Za-z]{2,}/.test(String(s).replace(/\{[^{}]*\}/g, ''))
  for (const [code, dict] of Object.entries(c.localeFiles ?? {})) {
    if (code === 'en') continue
    for (const [k, v] of Object.entries(en)) {
      if (typeof v !== 'string' || !latin(v) || dict?.[k] !== v) continue
      if (!(allow[k] ?? []).includes(code)) problems.push(`strings/${code}.json 的 ${k} 与英文相同（"${v}"）：请翻译，或在 contract/strings-same-as-en.json 说明保留原因`)
    }
  }
  for (const [k, codes] of Object.entries(allow)) {
    for (const code of codes) {
      if (c.localeFiles?.[code]?.[k] !== en[k]) problems.push(`contract/strings-same-as-en.json 的 ${k}/${code} 已不再与英文相同，请从清单删除`)
    }
  }
}

function checkStrings(c, problems) {
  const locales = Array.isArray(c.locales) ? c.locales : []
  if (locales.length !== 20) {
    problems.push(`locales.json 应定义 20 种语言，当前为 ${locales.length}`)
  }
  const knownCodes = new Set()
  for (const loc of locales) {
    if (!loc?.code || !loc?.wireCode || !loc?.nativeName || !loc?.englishName || !['ltr', 'rtl'].includes(loc?.dir)) {
      problems.push(`locales.json 条目字段不完整：${JSON.stringify(loc)}`)
    }
    if (knownCodes.has(loc.code)) problems.push(`locales.json 存在重复语言代码：${loc.code}`)
    knownCodes.add(loc.code)
  }
  for (const code of Object.keys(c.localeFiles ?? {})) {
    if (knownCodes.size > 0 && !knownCodes.has(code)) {
      problems.push(`contract/strings/${code}.json 不在 locales.json 支持列表内`)
    }
  }

  const strictAll = process.env.STRICT_ALL_LOCALES !== '0'
  if (strictAll) {
    for (const code of knownCodes) {
      if (!c.localeFiles?.[code]) {
        problems.push(`STRICT_ALL_LOCALES=1：缺少 contract/strings/${code}.json`)
      }
    }
  }

  const placeholders = (s) => [...String(s ?? '').matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort().join(',')
  const baseKeys = new Set(Object.keys(c.localeFiles?.['zh-Hans'] ?? c.strings ?? {}))
  for (const [code, dict] of Object.entries(c.localeFiles ?? {})) {
    for (const k of Object.keys(dict ?? {})) {
      if (!baseKeys.has(k)) {
        problems.push(`strings/${code}.json 含有未知键 ${k}（不在 zh-Hans.json 中）`)
      }
    }
  }

  // Brand tokens: every [[...]] must have a value in each language the brand offers (a misspelt or missing form would show on screen).
  for (const [code, tokens] of Object.entries(c.brand.tokens)) {
    for (const [k, text] of Object.entries(c.localeFiles?.[code] ?? {})) {
      for (const [, token] of String(text).matchAll(/\[\[([^\]]*)\]\]/g)) {
        if (typeof tokens[token] !== 'string') problems.push(`strings/${code}.json 的 ${k} 用了没有值的品牌令牌 [[${token}]]`)
      }
    }
  }

  for (const [k, v] of Object.entries(c.strings ?? {})) {
    const zh = v?.['zh-Hans']
    const en = v?.en
    if (typeof zh !== 'string' || zh.trim().length === 0) problems.push(`strings.json 的 ${k} 缺少 zh-Hans 文案`)
    if (typeof en !== 'string' || en.trim().length === 0) problems.push(`strings.json 的 ${k} 缺少 en 文案`)
    const zhPh = typeof zh === 'string' ? placeholders(zh) : ''
    if (typeof zh === 'string' && typeof en === 'string' && zhPh !== placeholders(en)) {
      problems.push(`strings.json 的 ${k} 占位符不一致：zh-Hans={${zhPh}} vs en={${placeholders(en)}}`)
    }
    if (strictAll) {
      for (const code of knownCodes) {
        const text = v?.[code]
        if (typeof text !== 'string' || text.trim().length === 0) {
          problems.push(`strings/${code}.json 的 ${k} 缺少 ${code} 文案`)
        }
      }
    }
    for (const [code, text] of Object.entries(v ?? {})) {
      if (code === 'zh-Hans' || code === 'en') {
        if (code === 'en' && typeof text === 'string' && CJK.test(text)) {
          problems.push(`strings/en.json 的 ${k} 含有未翻译汉字：${text}`)
        }
        continue
      }
      if (typeof text !== 'string' || text.trim().length === 0) {
        problems.push(`strings/${code}.json 的 ${k} 文案为空`)
        continue
      }
      if (typeof zh === 'string' && placeholders(text) !== zhPh) {
        problems.push(`strings/${code}.json 的 ${k} 占位符不一致：zh-Hans={${zhPh}} vs ${code}={${placeholders(text)}}`)
      }
      if (code === 'zh-Hant') {
        const simplified = [...new Set([...text].filter((ch) => SIMPLIFIED_ONLY.has(ch)))].join('')
        if (simplified) problems.push(`strings/zh-Hant.json 的 ${k} 含有简体字「${simplified}」：${text}`)
      }
      if (!CJK_ALLOWED_LOCALES.has(code) && CJK.test(text)) {
        problems.push(`strings/${code}.json 的 ${k} 含有未翻译汉字：${text}`)
      }
    }
  }

  if (strictAll) {
    const enDict = c.localeFiles?.en ?? {}
    for (const [code, dict] of Object.entries(c.localeFiles ?? {})) {
      if (code === 'zh-Hans' || code === 'en') continue
      const vals = Object.values(dict ?? {}).filter((s) => typeof s === 'string')
      const joined = vals.join('').replace(/\{[^{}]+\}|\s+/g, '')
      const scriptRe = TARGET_SCRIPT_RE[code]
      if (scriptRe && joined.length > 0) {
        const matched = (joined.match(scriptRe) ?? []).length
        const ratio = matched / joined.length
        if (ratio < 0.3) {
          problems.push(`strings/${code}.json 目标文字字符占比过低 (${(ratio * 100).toFixed(1)}% < 30%)，疑似未翻译`)
        }
      }
      const longKeys = Object.keys(enDict).filter((k) => (enDict[k] ?? '').length > 8)
      const sameAsEn = longKeys.filter((k) => dict?.[k] === enDict[k]).length
      if (longKeys.length > 0 && sameAsEn / longKeys.length > 0.2) {
        problems.push(`strings/${code}.json 与 en.json 完全相同的长句占比过高 (${sameAsEn}/${longKeys.length})，存在未翻译漏项`)
      }
    }
  }
}

/** 注释里的中文不算内联文案（说明为什么这么写常常要引用原文） */
function stripComments(text) {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '))
    .replace(/<!--[\s\S]*?-->/g, (m) => m.replace(/[^\n]/g, ' '))
    .split('\n')
    .map((l) => l.replace(/\/\/.*$/, ''))
    .join('\n')
}

function isAllowedCjkLine(rel, line) {
  if (ALLOWED_CJK_FILE_SUFFIXES.some((s) => rel.endsWith(s))) return true
  if (ALLOWED_CJK_LINE_PATTERNS.some((re) => re.test(line))) return true
  if (rel.endsWith('harmony/entry/src/main/ets/entryability/EntryAbility.ets') && line.includes("name: '走查项目'")) return true
  return false
}

function checkInline(c, problems) {
  const plain = []      // 无占位：整值查三种引号形态
  const segments = []   // 有占位：按 {x} 切开，中文片段逐行找原样出现（跨插值也能抓到）
  for (const v of Object.values(c.strings)) {
    const zh = v['zh-Hans']
    if (!zh.includes('{')) { plain.push(zh); continue }
    for (const seg of zh.split(/\{\w+\}/)) {
      if (seg.length >= MIN_SEGMENT && CJK.test(seg)) segments.push({ seg, zh })
    }
  }
  const files = [
    ...walk(join(c.root, 'ios', 'Sources'), ['.swift'], ['/Contract/']),
    ...walk(join(c.root, 'ios', 'Workdeck'), ['.swift'], ['L10n.generated.swift']),
    ...walk(join(c.root, 'ios', 'Shared'), ['.swift'], []),
    ...walk(join(c.root, 'ios', 'LiveActivity'), ['.swift'], []),
    ...walk(join(c.root, 'ios', 'Watch'), ['.swift'], []),
    ...walk(join(c.root, 'ios', 'WatchShared'), ['.swift'], []),
    ...walk(join(c.root, 'miniprogram', 'pages'), ['.ts', '.wxml'], []),
    ...walk(join(c.root, 'miniprogram', 'components'), ['.ts', '.wxml'], []),
    ...walk(join(c.root, 'miniprogram', 'utils'), ['.ts'], ['/utils/contract/', 'strings.ts']),
    ...walk(join(c.root, 'android', 'app', 'src', 'main'), ['.kt'], []),
    ...walk(join(c.root, 'harmony', 'entry', 'src', 'main'), ['.ets'], []),
  ]
  const appTs = join(c.root, 'miniprogram', 'app.ts')
  if (existsSync(appTs)) files.push(appTs)
  for (const f of files) {
    const rel = f.slice(c.root.length + 1)
    const text = stripComments(readFileSync(f, 'utf8'))
    for (const v of plain) {
      for (const form of [`"${v}"`, `'${v}'`, `>${v}<`]) {
        if (text.includes(form)) problems.push(`内联文案 ${form} 于 ${rel}：改用 strings.json 的键`)
      }
    }
    const seen = new Set()
    const lines = text.split('\n')
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i]
      for (const { seg, zh } of segments) {
        if (!line.includes(seg) || seen.has(seg)) continue
        seen.add(seg)
        problems.push(`内联文案片段「${seg}」（出自「${zh}」）于 ${rel}：改用 strings.json 的键`)
      }
      if (CJK.test(line) && !isAllowedCjkLine(rel, line)) {
        problems.push(`内联硬编码中文于 ${rel}:${i + 1}（${line.trim()}）：改用 strings.json 的键`)
      }
    }
  }
}

/** 签名材料不进仓（spec H11）：DevEco 自动签名会往 build-profile.json5 里写口令 */
function checkHarmonySigning(c, problems) {
  const p = join(c.root, 'harmony', 'build-profile.json5')
  if (existsSync(p) && /storePassword|keyPassword/.test(readFileSync(p, 'utf8')))
    problems.push('harmony/build-profile.json5 含签名口令：signingConfigs 不进仓，改回 []')
}

export function runChecks(root, { quick = false } = {}) {
  const problems = []
  const notes = []
  let c
  try { c = loadContract(root) } catch (e) { return { ok: false, problems: [`contract/ 读不进来：${e.message}`], notes } }
  checkManifest(c, problems)
  checkStrings(c, problems)
  checkSameAsEnglish(c, problems)
  checkReferences(c, problems)
  checkDataSchemas(c, problems)
  checkFixtures(c, problems)
  checkBillingFixture(c, problems)
  checkFixtureConsumers(c, notes)
  checkGenerated(c, problems)
  checkHarmonySigning(c, problems)
  checkApiPin(c, problems)
  // Moving the kit pin must not drop a listing of ours: gen.mjs removes store texts whose source is gone.
  if (c.brand.isDefault) for (const folder of missingListings(c)) problems.push(`默认品牌没有 ${folder} 的商店文案：brand-kit.lock 钉的提交太旧或缺文件`)
  if (!quick) checkInline(c, problems)
  return { ok: problems.length === 0, problems, notes }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2)
  const i = args.indexOf('--root')
  const root = resolve(i >= 0 ? args[i + 1] : join(dirname(fileURLToPath(import.meta.url)), '..', '..'))
  const r = runChecks(root, { quick: args.includes('--quick') })
  for (const n of r.notes ?? []) console.log('ℹ', n)
  if (!r.ok) { for (const p of r.problems) console.error('✗', p); process.exit(1) }
  console.log('契约校验通过')
}
