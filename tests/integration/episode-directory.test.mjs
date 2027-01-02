import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import test from 'node:test'
import {createContext, runInContext} from 'node:vm'

const assets = new URL('../../clients/apple/macOS/Sources/SparkMac/ReaderAssets/', import.meta.url)
const sources = ['reader.js', 'reader-rail.js', 'episode.js', 'episode-rail.js'].map(name => readFileSync(new URL(name, assets), 'utf8'))

function element(tag, text = '', className = '') {
  const attributes = new Map()
  const children = []
  const node = {
    tag, textContent: text ?? '', className, attributes, children, dataset: {}, style: {},
    firstChild: {textContent: text},
    classList: {
      add(name) { this.toggle(name, true) },
      remove(name) { this.toggle(name, false) },
      contains(name) { return node.className.split(' ').includes(name) },
      toggle(name, enabled) {
        const names = new Set(node.className.split(' ').filter(Boolean))
        if (enabled) names.add(name)
        else names.delete(name)
        node.className = [...names].join(' ')
      }
    },
    setAttribute(name, value) { attributes.set(name, value) },
    removeAttribute(name) { attributes.delete(name) },
    append(...nodes) { children.push(...nodes) },
    prepend(...nodes) { children.unshift(...nodes) },
    insertBefore(node, sibling) { children.splice(children.indexOf(sibling), 0, node) },
    replaceChildren(...nodes) { children.splice(0, children.length, ...nodes) },
    add(node) { children.push(node) },
    get firstElementChild() { return children[0] },
    get selectedOptions() { return children.filter(child => child.value === this.value) },
    querySelector(selector) { return children.find(child => child.attributes.has(selector.slice(1, -1))) },
    getBoundingClientRect() { return {top: 1000} },
    closest(selectors) {
      return selectors.split(',').some(selector =>
        selector === '[hidden]' ? this.hidden : selector.startsWith('.') && this.matches(selector)
      ) ? this : null
    },
    matches(selectors) {
      return selectors.split(',').some(selector => selector.startsWith('.')
        ? this.className.split(' ').includes(selector.slice(1))
        : selector === 'h2:not(.part)' ? tag === 'h2' && !this.matches('.part') : selector === tag)
    },
    addEventListener() {},
    scrollIntoView() { this.jumped = true }
  }
  return node
}

function render(nodes, {wide = true, chapterLabels, language = 'both', tab = 'article'} = {}) {
  const body = element('body'), root = element('article'), main = element('main')
  root.append(...nodes)
  const document = {
    body, documentElement: element('html'), createElement: element, getElementById() {}, addEventListener() {},
    querySelector: selector => selector === 'main' ? main : undefined
  }
  document.documentElement.style.getPropertyValue = () => ''
  const context = createContext({
    document, root, nodes, language,
    Option: function (text, value) { return Object.assign(element('option', text), {value}) },
    matchMedia: () => ({matches: wide, addEventListener() {}}),
    innerHeight: 700, scrollY: 0, scrollTo() {},
    window: {addEventListener() {}, webkit: {messageHandlers: {spark: {postMessage() {}}}}}
  })
  for (const source of sources) runInContext(source, context)
  context.model = {kind: '播客', docs: [{tab}], chapterLabels}
  runInContext(`
    parts.push({root, blocks: nodes, pairs: translations(root, model.docs[0].tab === 'speech')})
    setLanguage(language)
    episode = makeEpisode(model, {remove() {}})
  `, context)
  const [nav, rail] = body.children
  const visit = (node, predicate) => node && (predicate(node) ? node : node.children.map(child => visit(child, predicate)).find(Boolean))
  const label = visit(wide ? rail : nav, node => node.tag === 'label')
  const select = label?.firstElementChild
  return {
    label, select,
    get options() { return select?.children.slice(1) },
    rows: rail?.children[1].children,
    setLanguage(mode) { context.setLanguage(mode) }
  }
}

test('legacy chapter entries use the same safe caption in both directories', () => {
  const framed = '本节讨论：供需变化、库存与价格';
  const qualified = '新方案似乎会显著降低企业的运营成本和管理负担，但是只在小规模试点中成立，并且还没有覆盖外部合规费用';
  const first = element('h2', framed), second = element('h2', qualified)
  const {rows} = render([first, second])
  const {options} = render([first, second], {wide: false})
  assert.equal(rows[0].children[1].textContent, '供需变化、库存与价格')
  assert.equal(options[0].textContent, rows[0].children[1].textContent)
  assert.equal(rows[1].children[1].textContent, qualified)
  assert.equal(options[1].textContent, qualified)
  assert.equal(rows[0].title, framed)
  assert.equal(rows[0].attributes.get('aria-label'), '01 ' + framed)
  assert.equal(options[1].attributes.get('aria-label'), qualified)
  assert.equal(first.textContent, framed)
  rows[0].onclick()
  assert.equal(first.jumped, true)
})

test('stored aliases take priority and timed source headings stay accessible', () => {
  const title = '本节讨论：供需变化、库存与价格'
  const timed = element('h3', '1:05 ' + title)
  timed.append(element('a', '1:05'))
  const chapterLabels = [{title, short: '供需库存与价格变化'}]
  const {rows, options} = render([timed, element('h3', '12:30-13:00 时段的变化')], {chapterLabels})
  assert.equal(rows[0].children[0].textContent, '01:05')
  assert.equal(rows[0].children[1].textContent, '供需库存与价格变化')
  assert.equal(rows[0].attributes.get('aria-label'), timed.textContent)
  assert.equal(options[0].textContent, '1:05 供需库存与价格变化')
  assert.equal(rows[1].children[1].textContent, '12:30-13:00 时段的变化')
})

test('chapterless legacy text uses existing paragraph anchors and ignores chapter aliases', () => {
  const first = element('p', '市场并未全面复苏。' + '只在部分区域好转。'.repeat(200))
  const second = element('p', '复苏时间及范围仍有待确认。')
  const {rows, options} = render([first, second], {
    chapterLabels: [{title: first.textContent, short: '市场已经开始全面复苏'}]
  })
  assert.equal(rows.length, 2)
  assert.equal(rows[0].children[1].textContent, first.textContent)
  assert.equal(options[1].title, second.textContent)
  rows[1].onclick()
  assert.equal(second.jumped, true)
})

test('legacy combined notes can use their explicit section headings without stored aliases', () => {
  const section = element('h4', '本章介绍：渠道变化与经销商定价')
  const manuscript = element('p', '整理稿原文')
  const {rows} = render([
    element('h2', '小结'), element('h3', '分段'), section, element('h4', '第二个主题'),
    element('h2', '整理稿'), manuscript
  ])
  assert.equal(rows[0].children[1].textContent, '渠道变化与经销商定价')
  rows[0].onclick()
  assert.equal(section.jumped, true)
  assert.equal(manuscript.textContent, '整理稿原文')
})

for (const wide of [true, false]) {
  test(`single manuscript restores chapter navigation after changing languages (${wide ? 'wide' : 'narrow'})`, () => {
    const first = element('h3', 'Supply and demand'), second = element('h3', 'Pricing and inventory')
    const reader = render([
      first, element('blockquote', '供需变化'),
      second, element('blockquote', '价格与库存')
    ], {wide, language: 'zh', tab: 'speech'})

    assert.ok(first.matches('.translation-hidden'))
    assert.ok(second.matches('.translation-hidden'))
    function assertHiddenChapters() {
      assert.equal(reader.label?.hidden ?? true, true)
      assert.ok((reader.rows?.length ?? 0) < 2)
      assert.ok((reader.options?.length ?? 0) < 2)
    }
    assertHiddenChapters()

    for (const mode of ['en', 'both']) {
      reader.setLanguage(mode)
      assert.equal(reader.label?.hidden, false, 'switching language should show the chapter directory')
      const titles = [first.textContent, second.textContent]
      assert.deepEqual(reader.options.map(option => option.textContent), titles)
      assert.deepEqual(reader.rows.map(row => row.children[1].textContent), titles)
    }
    reader.rows[0].onclick()
    assert.equal(first.jumped, true)
    reader.select.value = '1'
    reader.select.onchange()
    assert.equal(second.jumped, true)
    reader.setLanguage('zh')
    assertHiddenChapters()
  })
}

test('short standalone text without chapter or paragraph navigation keeps the simple reader', () => {
  const reader = render([element('p', '只有一个短段落。')])
  assert.equal(reader.label, undefined)
  assert.equal(reader.rows, undefined)
})

test('single manuscript can gain paragraph anchors when switching languages', () => {
  const first = element('p', 'Demand rose in some regions. '.repeat(64))
  const second = element('p', 'Inventory remained high.')
  const reader = render([
    first, element('blockquote', '部分地区需求上升。'),
    second, element('blockquote', '库存仍处高位。')
  ], {language: 'zh', tab: 'speech'})

  assert.equal(reader.label.hidden, true)
  reader.setLanguage('en')
  assert.equal(reader.label.hidden, false)
  assert.equal(reader.select.attributes.get('aria-label'), '跳到段落')
  assert.deepEqual(reader.options.map(option => option.title), [first.textContent.trim(), second.textContent])
})
