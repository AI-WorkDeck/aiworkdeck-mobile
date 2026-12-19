// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// X27: the Personal, Workspace and Firm screens (and Home's dark records strip) sit on the design
// tokens, not on iOS system greys, so they match Home and Library in light and dark mode.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'

const read = (path: string) => readFileSync(new URL(`../ios/${path}`, import.meta.url), 'utf8')

const VIEWS = [
  'Sources/Features/Personal/PersonalWorkspaceView.swift',
  'Sources/Features/Workspace/WorkspaceView.swift',
  'Sources/Features/Firm/FirmInboxView.swift',
  'Sources/Features/Firm/FirmSheets.swift',
  'Sources/Features/Firm/FirmMatterView.swift',
  'Sources/Features/Home/HomeView.swift',
]

const FORBIDDEN = [
  'Color(.system', 'Color(.secondary', 'Color(.tertiary', 'Color(.separator',
  '.foregroundStyle(.secondary)', '.foregroundStyle(.tertiary)', '.foregroundStyle(.primary)',
  'Color.secondary', 'Color.primary', '.system(size:',
]

// Only Home's camera chrome keeps fixed sizes: SF Symbols drawn inside fixed 48pt / 74pt circles and a
// 44pt thumbnail placeholder, plus the mode switcher under the shutter. Scaling them with Dynamic Type
// would overflow their shapes; the camera is outside the X27 screens.
const ALLOWED: Record<string, string[]> = {
  'Sources/Features/Home/HomeView.swift': [
    '.font(.system(size: 13, weight: mode == m ? .semibold : .regular))',
    '.font(.system(size: 13))',
    '.font(.system(size: 22))',
    '.font(.system(size: 30, weight: .semibold))',
  ],
}

export function offTokenLines(path: string, source: string): string[] {
  const allowed = ALLOWED[path] ?? []
  return source.split('\n').flatMap((line, i) => {
    const code = line.replace(/\/\/.*$/, '').trim()
    if (!FORBIDDEN.some(p => code.includes(p)) || allowed.includes(code)) return []
    return [`${path}:${i + 1}: ${code}`]
  })
}

test('Personal, Workspace, Firm and Home records use design tokens, not system greys or fixed sizes', () => {
  assert.deepEqual(VIEWS.flatMap(path => offTokenLines(path, read(path))), [])
})

test('the scan catches the system colours and fixed sizes it guards against', () => {
  const sample = [
    'static let card = Color(.secondarySystemGroupedBackground)',
    'Text(a).foregroundStyle(Color(.tertiaryLabel))',
    'Text(b).foregroundStyle(.secondary)',
    'Text(c).foregroundStyle(Color.primary)',
    'Text(d).font(.system(size: 15))',
    '// Color.secondary in a comment is fine',
  ].join('\n')
  assert.equal(offTokenLines('x.swift', sample).length, 5)
})

test('Firm colours keep following light and dark mode through token pairs', () => {
  const firm = read('Sources/Features/Firm/FirmInboxView.swift')
  const block = firm.slice(firm.indexOf('enum FirmColor'))
  for (const name of ['accent', 'waiting', 'urgent', 'card', 'background', 'field']) {
    assert.match(block, new RegExp(`static let ${name} = T\\.LD\\.`), name)
  }
  const adaptive = read('Sources/Design/Adaptive.swift')
  assert.match(adaptive, /userInterfaceStyle == \.dark \? UIColor\(dark\) : UIColor\(light\)/)
  // Only existing tokens: every pair is built from T.L / T.D / T.S, no new hex values.
  assert.doesNotMatch(adaptive, /hex:/)
})

test('Watch start button uses the on-dark accent (contrast on the black Watch face)', () => {
  const watch = read('Watch/WorkdeckWatchApp.swift')
  assert.match(watch, /\.tint\(recorder\.recording \? T\.S\.failed : T\.S\.arrivedOnDark\)/)
  assert.doesNotMatch(watch, /T\.L\.accent/)
})

test('the type ramp scales with Dynamic Type', () => {
  const typography = read('Sources/Design/Typography.swift')
  const ramp = typography.slice(typography.indexOf('enum F'), typography.indexOf('enum A'))
  for (const name of ['hero', 'figure', 'display', 'title', 'heading', 'lead', 'body', 'small', 'micro', 'nano', 'mono']) {
    assert.match(ramp, new RegExp(`static func ${name}\\([^)]*\\)[^{]*\\{\\s*scaled\\(`), name)
  }
  assert.match(ramp, /\.custom\(systemFamily, size: size, relativeTo: style\)/)
})

test('text that carries information is never in the faint (decoration-only) colour', () => {
  for (const f of ['Sources/Features/Firm/FirmInboxView.swift', 'Sources/Features/Firm/FirmSheets.swift']) {
    const lines = read(f).split('\n')
    // A field's placeholder (prompt:) is the one text the faint role is for (spec 1.1; 5.0:1 since the visual upgrade).
    const bad = lines.map((l, i) => [i + 1, l] as const).filter(([, l]) => /Text\(/.test(l) && /fgFaint/.test(l) && !/prompt: Text\(/.test(l))
    assert.deepEqual(bad, [], `${f}: use fgMuted for text (fgFaint is about 2.5:1)`)
  }
})

// Visual upgrade (spec 1.1): T.LD.accent is the FILL (#1E4D45 / #3A7A6B) and T.LD.onAccent is white on it in both modes.
// A filled button names both on its own line, so it never inherits a text-accent tint from the screen.
test('filled buttons use the accent fill and the on-accent label colour', () => {
  const files = [
    'Sources/Features/Workspace/WorkspaceView.swift', 'Sources/Features/Firm/FirmMatterView.swift',
    'Sources/Features/Firm/FirmSheets.swift', 'Sources/Features/Queue/QueueView.swift',
    'Sources/Features/Settings/BackupConsentView.swift',
  ]
  for (const f of files) {
    const lines = read(f).split('\n')
    const bad = lines.map((l, i) => [i + 1, l] as const)
      .filter(([, l]) => l.includes('.borderedProminent') && !(l.includes('.tint(T.LD.accent)') && l.includes('T.LD.onAccent')))
    assert.deepEqual(bad, [], `${f}: add .tint(T.LD.accent).foregroundStyle(T.LD.onAccent)`)
  }
})

test('only the Personal TabView sets the window colour scheme, and only for Capture (POLISH M42)', () => {
  // preferredColorScheme is window-wide: one inside a tab forced every tab dark.
  // R2 (dev-board#2342): Capture's audio mode follows the system too, so the dark is also lifted there.
  const personal = read('Sources/Features/Personal/PersonalWorkspaceView.swift')
  const uses = personal.match(/\.preferredColorScheme\([^)]*\)/g) ?? []
  assert.deepEqual(uses, ['.preferredColorScheme(model.selectedTab == "capture" && !account.captureAudioMode ? .dark : nil)'])
  const app = read('Sources/App/WorkdeckApp.swift')
  const flow = app.slice(app.indexOf('struct CaptureFlowView'))
  const inFlow = (flow.match(/\.preferredColorScheme\([^)]*\)/g) ?? [])
  // Routes in its full-screen covers are their own presentations and may set it; the flow itself only as a cover.
  const body = flow.slice(0, flow.indexOf('.fullScreenCover')) + flow.slice(flow.indexOf('.toolbar('))
  assert.deepEqual(body.match(/\.preferredColorScheme\([^)]*\)/g) ?? [], ['.preferredColorScheme(onClose == nil || model.captureAudioMode ? nil : .dark)'])
  assert.ok(inFlow.length >= 1)
  for (const f of ['Sources/Features/Firm/FirmInboxView.swift', 'Sources/Features/Firm/FirmMatterView.swift', 'Sources/Features/Firm/FirmSheets.swift']) {
    assert.doesNotMatch(read(f), /\.preferredColorScheme\(/, f)
  }
})

test('the projects screen opened over Capture follows the phone, not a fixed light scheme (dev-board#2342)', () => {
  const app = read('Sources/App/WorkdeckApp.swift')
  const flow = app.slice(app.indexOf('struct CaptureFlowView'))
  const route = flow.slice(flow.indexOf('case .workspace:'), flow.indexOf('case .library:'))
  assert.match(route, /WorkspaceView\(/)
  assert.match(route, /\.followsSystemAppearance\(\)/)
  assert.doesNotMatch(route, /preferredColorScheme/)
})

test('the adaptive set has every spec 1.1 role, built only from contract tokens (visual upgrade)', () => {
  const adaptive = read('Sources/Design/Adaptive.swift')
  const roles = ['page', 'groupedPage', 'card', 'raised', 'track', 'fg', 'fgMuted', 'fgFaint', 'rule', 'ruleStrong',
    'accent', 'accentText', 'onAccent', 'danger', 'warning']
  for (const name of roles) assert.match(adaptive, new RegExp(`static let ${name} = pair\\(`), name)
  // accent is the fill, accentText the text accent; white on the fill in both modes.
  assert.match(adaptive, /static let accent = pair\(T\.L\.accent, T\.D\.accent\)/)
  assert.match(adaptive, /static let accentText = pair\(T\.L\.accent, T\.S\.arrivedOnDark\)/)
  assert.match(adaptive, /static let onAccent = pair\(\.white, \.white\)/)
  // Older names stay, so call sites written before the upgrade still compile.
  for (const name of ['surface', 'failedText', 'field', 'bar', 'selection', 'pillText']) {
    assert.match(adaptive, new RegExp(`static let ${name} = `), name)
  }
})

test('accent-coloured text and screen tints read accentText, not the fill', () => {
  for (const f of ['Sources/Features/Personal/PersonalWorkspaceView.swift', 'Sources/Features/Workspace/WorkspaceView.swift']) {
    assert.doesNotMatch(read(f), /\.tint\(T\.LD\.accent\)\s*$/m, f)
  }
  assert.match(read('Sources/Features/Firm/FirmInboxView.swift'), /static let accent = T\.LD\.accentText/)
})

// Visual upgrade round 1 (spec 4, D1): the account sheet and the Assistant follow the phone from every entry point.
test('the account sheet and the Assistant use only adaptive roles, and the sheet over Capture follows the phone', () => {
  for (const f of ['Sources/Features/Settings/SettingsView.swift', 'Sources/Features/Personal/PersonalMessageView.swift',
    'Sources/Design/Kit.swift']) {
    assert.doesNotMatch(read(f), /\bT\.(L|D)\.\w+/, f)
  }
  const postpaidRow = read('Sources/Features/Settings/PostpaidSection.swift').split('final class PostpaidModel')[0]
  assert.doesNotMatch(postpaidRow, /\bT\.(L|D)\.\w+/)
  const app = read('Sources/App/WorkdeckApp.swift')
  const flow = app.slice(app.indexOf('struct CaptureFlowView'))
  const route = flow.slice(flow.indexOf('case .settings:'), flow.indexOf('case .projects:'))
  assert.match(route, /SettingsView\(/)
  assert.match(route, /\.followsSystemAppearance\(\)/)
  assert.doesNotMatch(route, /preferredColorScheme/)
  assert.doesNotMatch(read('Sources/Features/Settings/SettingsView.swift'), /settings\.signedIn/)
})

// Visual upgrade round 2, part A: the account-side and review screens follow the phone from every entry point,
// use only the adaptive roles and the type roles, and no sheet pins a light scheme any more.
test('account-side and review screens use only adaptive roles and type roles (visual upgrade round 2, part A)', () => {
  const files = [
    'Sources/Features/Auth/LoginView.swift', 'Sources/Features/Auth/PrivacyConsentView.swift',
    'Sources/Features/Settings/BackupConsentView.swift', 'Sources/Features/Settings/SubscriptionView.swift',
    'Sources/Features/Settings/RechargeView.swift', 'Sources/Features/Settings/PostpaidSection.swift',
    'Sources/Features/Firm/FirmSheets.swift', 'Sources/Features/Firm/FirmMatterView.swift', 'Sources/Features/Firm/FirmInboxView.swift',
    'Sources/Features/Personal/ConversationCopyView.swift', 'Sources/Features/Personal/PersonalAssistantReportView.swift',
    'Sources/Features/Personal/PersonalWorkspaceView.swift', 'Sources/Design/Kit+PartA.swift',
  ]
  for (const f of files) {
    const source = read(f)
    assert.doesNotMatch(source, /\bT\.(L|D)\.\w+/, `${f}: use T.LD roles`)
    assert.doesNotMatch(source, /\.preferredColorScheme\(\.light\)/, `${f}: follow the phone`)
    // Stock text styles and the sizes below `small` (nano 10, micro 11) are gone from these screens.
    assert.doesNotMatch(source, /\.font\(\.(body|callout|caption2?|headline|subheadline|footnote|title2?|title3)\b/, `${f}: use T.F roles`)
    // The Assistant's source pills are unchanged by the upgrade (spec 3, C9) and keep their date caption.
    if (!f.endsWith('PersonalWorkspaceView.swift')) assert.doesNotMatch(source, /T\.F\.(nano|micro)\(/, `${f}: nothing below small`)
    assert.doesNotMatch(source, /\.borderedProminent|Eyebrow\(/, `${f}: kit buttons and labels`)
  }
  const app = read('Sources/App/WorkdeckApp.swift')
  const root = app.slice(app.indexOf('private struct RootView'), app.indexOf('private var runsRecordingLifecycle'))
  assert.doesNotMatch(root, /LoginView\(\)[^\n]*\n\s*\.preferredColorScheme/, 'login follows the phone')
  assert.match(root, /BackupConsentView\(\)\.environment\(model\)\.followsSystemAppearance\(\)/, 'the first-run backup prompt follows the phone over Capture')
  const settings = read('Sources/Features/Settings/SettingsView.swift')
  assert.doesNotMatch(settings, /preferredColorScheme/)
})

// Visual upgrade round 2, part B: non-dark capture-side and file screens follow the phone and use adaptive/type roles.
test('non-dark part B screens use only adaptive roles and never pin light (visual upgrade round 2, part B)', () => {
  const files = [
    'Sources/Features/Queue/QueueView.swift',
    'Sources/Features/Auth/ProjectPickerView.swift',
    'Sources/Features/Workspace/WorkspaceView.swift',
    'Sources/Design/Kit+PartB.swift',
  ]
  for (const f of files) {
    const source = read(f)
    assert.doesNotMatch(source, /\bT\.(L|D)\.\w+/, `${f}: use T.LD roles`)
    assert.doesNotMatch(source, /\.preferredColorScheme\(\.light\)/, `${f}: follow the phone`)
    assert.doesNotMatch(source, /T\.F\.(nano|micro)\(/, `${f}: nothing below small`)
  }
  const app = read('Sources/App/WorkdeckApp.swift')
  assert.doesNotMatch(app, /\.preferredColorScheme\(\.light\)/, 'WorkdeckApp has no leftover light-only scheme pins')
})

// X10: turning the Assistant or Calendar sync off must not read like closing a screen.
test('"turn off" differs from "close" in every language', () => {
  for (const file of readdirSync(new URL('../contract/strings/', import.meta.url))) {
    const s = JSON.parse(readFileSync(new URL(`../contract/strings/${file}`, import.meta.url), 'utf8'))
    assert.notEqual(s['personal.turnOff'], s['common.close'], file)
  }
})
