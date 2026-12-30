// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { blocks } from '../scripts/sync-mp-legal.mjs'

const fillerParagraphs = Array.from({ length: 20 }, (_, i) => `<p>正文段落 ${i + 1}</p>`).join('')

test('sync-mp-legal blocks() preserves <aside role="note"> notice boxes (inline text, inline tags, single quotes, and nested blocks)', () => {
  const html = `
    <html><body>
      <main>
        <h1>用户协议</h1>
        <aside role="note" class="notice">重要提示：<strong>人工智能生成内容</strong>仅供参考，请核实后使用。</aside>
        <aside dir="auto" role='note'>Reference notice for international users &amp; teams.</aside>
        <aside role="note">
          <h3>特别说明</h3>
          <p>第一条提示。</p>
          <ul><li>列表项甲</li></ul>
        </aside>
        <nav><p>目录项不应进入正文</p></nav>
        <aside class="sidebar"><nav><p>侧栏目录不应进入正文</p></nav></aside>
        ${fillerParagraphs}
      </main>
    </body></html>
  `
  const result = blocks(html)
  const texts = result.map((b: { kind: string; text: string }) => `${b.kind}:${b.text}`)
  assert.ok(texts.includes('title:用户协议'))
  assert.ok(texts.includes('text:重要提示：人工智能生成内容仅供参考，请核实后使用。'), `expected inline note block, got: ${texts.slice(0, 6).join(' | ')}`)
  assert.ok(texts.includes('text:Reference notice for international users & teams.'), `expected single-quoted role='note' block`)
  assert.ok(texts.includes('heading:特别说明'), 'expected nested heading inside note aside')
  assert.ok(texts.includes('text:第一条提示。'), 'expected nested paragraph inside note aside')
  assert.ok(texts.includes('item:列表项甲'), 'expected nested list item inside note aside')
  assert.equal(texts.some((s: string) => s.includes('目录项不应进入正文')), false)
  assert.equal(texts.some((s: string) => s.includes('侧栏目录不应进入正文')), false)
})
