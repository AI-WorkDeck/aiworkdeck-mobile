# 商店文案字段映射

**当前文案以本目录为准（2026-11-24 起）。** `../play-submission/listing-*.txt` 是 2026-10-29 首次上架时提交的
存档（1.3.1），不再更新；下次在 Play Console / 国内商店改文案时，从本目录复制。

来源：`fastlane/metadata/zh-Hans/*.txt`（中文）与
`fastlane/metadata/en-US/*.txt`（英文），按 Android 各商店的字段结构拆分、核对字数上限后落地。
这里的 `.txt` 是生成物，不入库：改主仓 `brand/aiworkdeck/store/`（各渠道一份，iOS 先改），更新说明改本仓 `release-notes/`，再跑 `npm run brand:gen`。

## Google Play Console

| 文件 | Play Console 字段 | 上限 | 本文件字数 |
|---|---|---|---|
| `en-US/title.txt` | App name | 30 | 11 |
| `en-US/short_description.txt` | Short description | 80 | 77 |
| `en-US/full_description.txt` | Full description | 4000 | 2296 |
| `en-US/release_notes.txt` | Release notes（当前版本） | 500 | 231 |

`zh-Hans/*` 不直接对应 Play 表单字段（Play 商店页走 `en-US` 一份语言，暂不在 Play Console
额外配置简体中文 listing）；留着是为了给国内六家商店复用同一份文案来源，见下表。

## 国内应用商店（华为 AGC / 应用宝 / 小米 / OPPO / vivo / 荣耀 等）

| 文件 | 国内商店字段 | 上限 | 本文件字数 |
|---|---|---|---|
| `zh-Hans/title.txt` | 应用名称 | 各商店 15-30 不等 | 11 |
| `zh-Hans/short_description.txt` | 一句话简介 / 应用简介 | 各商店 30-80 不等 | 13 |
| `zh-Hans/full_description.txt` | 应用介绍 / 应用描述 | 各商店 700-4000 不等 | 593 |
| `zh-Hans/release_notes.txt` | 更新说明 / 版本更新内容 | 各商店 500 上下 | 60 |

各商店具体字数上限见 `checklist-cn-stores.md`；已标注「待核」的以各商店后台实际表单为准。

## zh-Hant（2026-11-25 新增，lane X）

`zh-Hant/*` 是 Play Console「中文（台灣）」listing 的四个字段，字数上限同 en-US（30 / 80 / 4000 / 500），由 `scripts/store-shots/check-copy.mjs` 一并检查。
Android 国际版没有律所审阅（`FIRM_REVIEW` 只在国内版为 true；2026-12-14 用签名国际包 1.8.0 核对，设置页无此入口），
Android 也没有 Apple Watch，所以 zh-Hant / en-US 的安卓文案都不写这两项；iOS 文案（fastlane/metadata）照常写。

**Google Play 版不写「个人助理与日程」**（2026-12-14）：国际版应用内提示这两项需要 Pro，而 Pro 目前只在中国大陆版提供，
所以 en-US / zh-Hant 的描述与更新说明都不把它们列为可用功能。zh-Hans 供国内商店使用，照常写。
