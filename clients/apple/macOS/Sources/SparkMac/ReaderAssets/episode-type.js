'use strict'

window.styleEpisode = function styleEpisode(model) {
  if (model?.kind !== '播客') return
  const main = document.querySelector('main')
  if (!main) return

  const header = main.querySelector(':scope > header')
  header?.classList.add('episode-type-heading')
  header?.querySelector(':scope > .source')?.classList.add('episode-type-source')
  // 备注也使用 .meta，来源栏只处理阅读器生成的第一条元数据。
  header?.querySelector(':scope > div.meta')?.classList.add('episode-type-date')

  const normalize = text => text.trim().replace(/\s+/gu, ' ')
  const title = normalize(model.title || '')
  const summary = /^(?:单集小结|小结|节目总结|内容摘要(?:[（(](?:原文摘录|本机模型分段总结)[）)])?)$/u
  const manuscript = /^(?:整理稿|英文整理稿|演讲稿|原文|英文原文|文字记录|完整文字记录|全文实录)$/u
  const speakerPrefix = /^\s*(?:(?:发言人|说话人|Speaker)\s*(?:\d+|[A-Z])|主持人|嘉宾|Host|Guest)(?:\s*[:：]\s*|[^\S\n]*　\s*)/iu
  const speakerLabel = /^(?:[\p{L}\p{M}][\p{L}\p{M}\p{N} .·'’()（）-]{0,49})(?:[:：])?$/u
  const turnTime = /[ \t\u00a0　]+(\d{1,3}:[0-5]\d(?::[0-5]\d)?)\s*$/u
  const fieldNames = {
    '所属节目': '所属节目', '节目': '所属节目', '来源': '来源', '嘉宾': '嘉宾',
    '时长': '节目时长', '节目时长': '节目时长',
    '播出': '播出时间', '播出时间': '播出时间', '播出日期': '播出时间',
    '发布': '播出时间', '发布时间': '播出时间', '发布日期': '播出时间', '发表时间': '播出时间',
    '收录': '收录时间', '收录时间': '收录时间', '剪藏': '收录时间', '剪藏时间': '收录时间',
    captured_at: '收录时间',
    '链接': '原始节目', '原文链接': '原始节目', '原始节目': '原始节目',
    '字幕来源': '字幕来源', '文字记录来源': '文字记录来源', '转写语言': '转写语言',
    '发言人': '发言人', '整理稿见': '整理稿见', '单集笔记': '单集笔记', '说明': '整理说明',
  }
  const fieldOrder = [
    '所属节目', '来源', '嘉宾', '播出时间', '节目时长', '收录时间', '字幕来源',
    '文字记录来源', '转写语言', '发言人', '整理说明', '原始节目', '整理稿见', '单集笔记',
  ]
  const fields = new Map()

  function addField(name, value) {
    if (!name || !normalize(value.textContent)) return
    const values = fields.get(name) || []
    if (value.querySelector('a') || !values.some(other => normalize(other.textContent) === normalize(value.textContent))) {
      values.push(value)
      fields.set(name, values)
    }
  }

  function linkedValue(value, part) {
    const node = document.createElement('dd')
    if (/^https?:\/\/[^\s<>]+$/iu.test(value)) {
      const link = document.createElement('a')
      link.href = value
      link.textContent = value
      wireLink(link, part)
      node.append(link)
    } else node.textContent = value
    return node
  }

  function openingMetadata(article, part) {
    const opening = [...article.children].filter(node => !node.matches('.part,.attachment'))
    if (opening[0]?.matches('h1')) opening.shift()
    for (const list of opening) {
      if (!list.matches('ul') || !list.children.length) break
      const entries = [...list.children].map(item => {
        if (!item.matches('li') || item.querySelector('ul,ol,blockquote,hr,pre,table,br,img,video,audio,input,button') ||
            (item.querySelector('p') && (item.children.length !== 1 || !item.firstElementChild.matches('p')))) return null
        const raw = item.textContent
        const field = raw.match(/^\s*([^:：\n]+)[:：]\s*(\S[\s\S]*)$/u)
        const name = field && Object.hasOwn(fieldNames, field[1].trim()) && fieldNames[field[1].trim()]
        if (!name || (name === '整理说明' && !/^(?:原文为|本文由 AI (?:整理|基于自动字幕))/u.test(field[2]))) return null
        return { item, name, prefix: raw.length - field[2].length, text: normalize(field[2]) }
      })
      if (entries.some(entry => !entry)) break
      for (const { item, name, prefix, text } of entries) {
        if (name === '原始节目' && !item.querySelector('a')) {
          addField(name, linkedValue(text, part))
          continue
        }
        const clone = (item.firstElementChild?.matches('p') ? item.firstElementChild : item).cloneNode(true)
        const links = item.querySelectorAll('a')
        clone.querySelectorAll('a').forEach((link, index) => { link.onclick = links[index].onclick })
        clone.querySelectorAll('[id]').forEach(node => node.removeAttribute('id'))
        clone.querySelectorAll('mark').forEach(mark => mark.replaceWith(...mark.childNodes))
        const walker = document.createTreeWalker(clone, NodeFilter.SHOW_TEXT)
        let remaining = prefix
        while (remaining && walker.nextNode()) {
          const node = walker.currentNode
          const length = Math.min(remaining, node.length)
          node.deleteData(0, length)
          remaining -= length
        }
        const value = document.createElement('dd')
        value.append(...clone.childNodes)
        // Old exports omit angle brackets around paths containing spaces.
        // Only repair this known link in the presentation copy of the metadata.
        if (name === '整理说明' && !value.children.length) {
          const match = value.textContent.match(/\[原始文字记录\]\((\.\.\/transcripts\/[^/\n]+\.md)\)/u)
          if (match) {
            const link = document.createElement('a')
            link.setAttribute('href', match[1])
            link.textContent = '原始文字记录'
            wireLink(link, part)
            value.replaceChildren(value.textContent.slice(0, match.index), link,
              value.textContent.slice(match.index + match[0].length))
          }
        }
        addField(name, value)
      }
      // Leave the indexed list items and their text intact for saved positions and marks.
      list.classList.add('episode-type-metadata')
    }
  }

  function readFrontMatter(doc, part) {
    const yaml = doc?.markdown?.match(/^\uFEFF?---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/u)?.[1]
    if (!yaml) return
    for (const match of yaml.matchAll(/^([^:\n]+):[ \t]*([^\r\n]+)$/gm)) {
      const key = match[1].trim()
      if (!Object.hasOwn(fieldNames, key)) continue
      const name = fieldNames[key]
      let value = match[2].trim().replace(/^(["'])([\s\S]*)\1$/u, '$2')
      if (name === '所属节目') value = value.replace(/^\[\[([^\]]+)\]\]$/u, '$1')
      if (name === '嘉宾' && value.startsWith('[')) {
        try {
          const guests = JSON.parse(value)
          if (Array.isArray(guests)) value = guests.join('、')
        } catch { /* Keep the original scalar when the YAML list is not JSON. */ }
      }
      const existing = fields.get(name) || []
      if ((name === '收录时间' && existing.length) ||
          existing.some(other => normalize(other.textContent) === value)) continue
      addField(name, linkedValue(value, part))
    }
  }

  function publicationDate(value) {
    const date = normalize(value).match(/^(\d{4})(?:年|[-/.])(\d{1,2})(?:月|[-/.])(\d{1,2})(?:日|(?=[T\s]|$))/u)
    if (!date) return ''
    const [year, month, day] = date.slice(1).map(Number)
    const parsed = new Date(Date.UTC(year, month - 1, day))
    if (parsed.getUTCFullYear() !== year || parsed.getUTCMonth() !== month - 1 || parsed.getUTCDate() !== day) return ''
    return `${year}年${month}月${day}日`
  }

  function durationLabel(seconds) {
    const hours = Math.floor(seconds / 3600)
    const minutes = Math.floor(seconds / 60) % 60
    return [hours && `${hours} 小时`, minutes && `${minutes} 分`, `${seconds % 60} 秒`].filter(Boolean).join(' ')
  }

  function appendEpisodeInfo() {
    for (const [part, doc] of (model.docs || []).entries()) readFrontMatter(doc, part)
    const guests = Array.isArray(model.episodeGuests)
      ? [...new Set(model.episodeGuests.filter(name => typeof name === 'string').map(normalize).filter(Boolean))]
      : []
    if (guests.length) addField('嘉宾', linkedValue(guests.join('、'), 0))
    if (!fields.has('所属节目')) {
      addField('所属节目', linkedValue((model.source || '').replace(/(?:\s*\/\s*|^)播客\s*$/u, '').trim(), 0))
    }
    const dates = fields.get('播出时间') || []
    const date = dates.map(value => publicationDate(value.textContent)).find(Boolean)
    if (date && dates.every(value => !value.querySelector('a') && publicationDate(value.textContent) === date)) {
      fields.set('播出时间', [linkedValue(date, 0)])
    }
    const durations = fields.get('节目时长') || []
    const recorded = (durations.find(value => /^\s*\d/u.test(value.textContent)) || durations[0])?.textContent.trim() || ''
    const clock = recorded.match(/^(约\s*)?(?:(\d+):)?(\d+):([0-5]\d)$/u)
    let duration = recorded
    if (Number.isFinite(model.durationSeconds) && model.durationSeconds >= 1) {
      duration = durationLabel(Math.floor(model.durationSeconds))
    } else if (clock) {
      const seconds = Number(clock[2] || 0) * 3600 + Number(clock[3]) * 60 + Number(clock[4])
      duration = (clock[1] ? '约 ' : '') + durationLabel(seconds)
    }
    if (duration && durations.every(value => !value.querySelector('a'))) {
      fields.set('节目时长', [linkedValue(duration, 0)])
    }
    const top = header?.querySelector(':scope > .episode-type-date')
    if (top && (date || duration)) top.textContent = [date || model.info, duration].filter(Boolean).join('　·　')

    const details = main.querySelector(':scope > details#episode-info') || document.createElement('details')
    details.id = 'episode-info'
    const summary = document.createElement('summary')
    summary.textContent = '节目资料'
    const list = document.createElement('dl')
    const seen = new Set()
    for (const name of fieldOrder) {
      const values = fields.get(name) || []
      const noteLink = name === '单集笔记' && values.find(value => value.querySelector('a[href]'))
      for (const value of noteLink ? [noteLink] : values) {
        const text = normalize(value.textContent)
        const key = name + '\n' + text
        // A visible URL identifies the link. Other shared labels may point to different documents.
        if (seen.has(key) && (!value.querySelector('a') || /^https?:\/\/\S+$/iu.test(text))) continue
        seen.add(key)
        const label = document.createElement('dt')
        label.textContent = name
        list.append(label, value)
      }
    }
    if (!list.childElementCount) {
      const empty = document.createElement('div')
      empty.textContent = model.info || '暂无节目资料'
      details.replaceChildren(summary, empty)
    } else details.replaceChildren(summary, list)
    main.append(details)
  }

  function styleTimedTurn(paragraph) {
    if (paragraph.classList.contains('episode-type-turn')) return true
    const text = paragraph.textContent
    const time = text.match(turnTime)
    if (!time) return false
    const label = text.slice(0, time.index)
    const strong = paragraph.firstElementChild
    const boldLabel = strong?.matches('strong,b') &&
      (normalize(strong.textContent) === normalize(text) || normalize(strong.textContent) === normalize(label))
    if (!speakerLabel.test(label.trim()) || /\n/u.test(label.trim()) ||
        (!boldLabel && !time[0].startsWith('　'))) return false

    paragraph.classList.add('episode-type-turn')
    const start = time.index + time[0].indexOf(time[1])
    const end = start + time[1].length
    const walker = document.createTreeWalker(paragraph, NodeFilter.SHOW_TEXT)
    let offset = 0
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const next = offset + node.data.length
      if (start >= offset && end <= next) {
        // Keep existing marks and links in place. A time split across inline nodes
        // keeps the paragraph styling without moving any of those nodes.
        if (end < next) node.splitText(end - offset)
        const value = start === offset ? node : node.splitText(start - offset)
        const timestamp = document.createElement('span')
        timestamp.className = 'episode-type-turn-time'
        value.before(timestamp)
        timestamp.append(value)
        break
      }
      offset = next
    }
    return true
  }

  function styleTurn(paragraph) {
    if (styleTimedTurn(paragraph)) return
    if (paragraph.querySelector(':scope > .episode-type-speaker')) return
    const first = paragraph.firstChild
    if (first?.nodeType === Node.TEXT_NODE) {
      const prefix = first.data.match(speakerPrefix)
      if (prefix) {
        const remainder = first.splitText(prefix[0].length)
        // Keep the same text in the same indexed block, including the original separator.
        const label = document.createElement('span')
        label.className = 'episode-type-speaker'
        paragraph.insertBefore(label, remainder)
        label.append(first)
      }
    } else if (first?.nodeType === Node.ELEMENT_NODE && first.matches('strong,b')) {
      const text = normalize(first.textContent)
      if (!speakerLabel.test(text)) return
      if (/[:：]$/.test(text)) first.classList.add('episode-type-speaker')
      else if (/^\s*[:：]/u.test(first.nextSibling?.textContent || '')) {
        const separator = first.nextSibling
        if (separator.nodeType !== Node.TEXT_NODE) return
        const prefix = separator.data.match(/^\s*[:：][ \t]*/u)
        if (!prefix) return
        separator.splitText(prefix[0].length)
        first.append(separator)
        first.classList.add('episode-type-speaker')
      }
    }
  }

  function stylePoint(item) {
    const container = item.firstElementChild?.matches('p') ? item.firstElementChild : item
    const label = container.firstElementChild
    if (label?.matches('strong') && label === container.firstChild) {
      if (/^(?:　|\s*[:：]|\n)/u.test(label.nextSibling?.textContent || '') ||
          /[:：]$/u.test(normalize(label.textContent)) || label.nextElementSibling?.matches('br')) {
        label.classList.add('episode-type-point-title')
      }
      return
    }
    const text = container.firstChild
    if (text?.nodeType !== Node.TEXT_NODE) return
    const prefix = text.data.match(/^[^。！？；：\n]{2,28}：(?!\s*$)/u)
    if (!prefix) return
    text.splitText(prefix[0].length)
    const heading = document.createElement('span')
    heading.className = 'episode-type-point-title'
    text.before(heading)
    heading.append(text)
  }

  for (const [index, article] of [...main.querySelectorAll(':scope > article')].entries()) {
    article.classList.add('episode-type-body')
    openingMetadata(article, index)
    const doc = model.docs?.[index]
    let inSummary = doc?.tab === 'note' || doc?.label === '小结'
    let atStart = true
    let sawSummary = false
    for (const node of article.children) {
      if (node.matches('.part,.attachment')) continue
      if (node.matches('h1,h2,h3,h4,h5,h6')) {
        const text = normalize(node.textContent)
        if (atStart && title && title === text) {
          node.classList.add('episode-type-redundant')
          continue
        }
        if (atStart && node.matches('h1,h2') && summary.test(text) &&
            (inSummary || doc?.tab === 'article' || !doc?.tab)) {
          inSummary = sawSummary = true
          // Keep descriptive titles, such as 内容摘要（原文摘录）, in view.
          if (text === '单集小结' || text === '小结' || text === '节目总结') {
            node.classList.add('episode-type-redundant')
          }
        } else if ((atStart || sawSummary) && (atStart ? node.matches('h1,h2') : node.matches('h2')) &&
                   manuscript.test(text) && (!inSummary || sawSummary)) {
          node.classList.add('episode-type-redundant')
          inSummary = sawSummary = false
        }
        if (/^🗣/u.test(text)) node.classList.add('episode-type-turn')
        if (text === '本期要点') {
          const before = node.previousElementSibling
          if (before?.matches('blockquote:not(.translated-zh), p:not(.original-en, .episode-type-turn, :has(> a))')) {
            before.classList.add('episode-type-lead')
            before.dataset.episodePointsHeading = text
            node.classList.add('episode-type-points-heading')
          }
          let list = node.nextElementSibling
          while (list?.matches('p,blockquote.translated-zh')) {
            list.classList.add('episode-type-lead')
            list = list.nextElementSibling
          }
          if (list?.matches('ul,ol')) {
            list.classList.add('episode-type-points')
            list.querySelectorAll(':scope > li').forEach(stylePoint)
          }
        }
      }
      if (!inSummary && node.matches('p,blockquote')) {
        if (node.matches('p')) styleTurn(node)
        else node.querySelectorAll(':scope > p').forEach(styleTurn)
      }
      // An original-source link or divider may sit between the file title and its edition heading.
      const sourceLink = node.matches('p:has(> a:only-child)') &&
        normalize(node.textContent) === normalize(node.firstElementChild.textContent)
      if (!node.matches('hr') && !sourceLink) atStart = false
    }
  }
  appendEpisodeInfo()
}

window.showEpisodeInfo = function showEpisodeInfo() {
  const details = document.querySelector('main > details#episode-info')
  if (!details) return
  const reveal = () => {
    details.open = true
    details.querySelector('summary')?.focus({ preventScroll: true })
    details.scrollIntoView({ block: 'start' })
  }
  const modal = document.querySelector('#subtitle-viewer[open]')
  if (modal) {
    // The dialog restores its previous focus on close. Move focus after that handler.
    modal.addEventListener('close', reveal, { once: true })
    modal.close()
  } else reveal()
}
