// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2339: while a project file is open, the button that closes the file and the one that leaves the projects
// say which is which. On iPhone both are on screen at once.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'

const read = (path: string) => readFileSync(new URL('../' + path, import.meta.url), 'utf8')

test('iOS projects: no bare Close; the file and the projects each have their own label', () => {
  const source = read('ios/Sources/Features/Workspace/WorkspaceView.swift')
  assert.doesNotMatch(source, /common\.close/)
  assert.equal([...source.matchAll(/tr\("workspace\.closeProjects"\)/g)].length, 2)
  assert.equal([...source.matchAll(/tr\("workspace\.closeFile"\)/g)].length, 1)
})

test('Android file reader: the button says it closes the file', () => {
  const source = read('android/app/src/main/kotlin/com/aiworkdeck/mobile/features/workspace/ProjectContents.kt')
  assert.doesNotMatch(source, /common\.close/)
  assert.match(source, /tr\("workspace\.closeFile"\)/)
})

test('the two labels differ from each other and from a plain Close in every language', () => {
  const dir = new URL('../contract/strings/', import.meta.url)
  for (const file of readdirSync(dir)) {
    const s = JSON.parse(readFileSync(new URL(file, dir), 'utf8'))
    assert.equal(new Set([s['workspace.closeFile'], s['workspace.closeProjects'], s['common.close']]).size, 3, file)
  }
})
