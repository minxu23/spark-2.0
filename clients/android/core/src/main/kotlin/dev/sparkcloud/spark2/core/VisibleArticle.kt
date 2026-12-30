package dev.sparkcloud.spark2.core

/** Inspect the rendered tree but transform an inert copy. Never scroll, reveal, or submit anything. */
object VisibleArticle {
    const val SCRIPT = """
    const publicLink = value => {
      try {
        const u = new URL(value, location.href)
        const secret = /token|cookie|password|passwd|session|credential|secret|signature|authorization|api[_-]?key|^(code|auth|ticket|sid|sig|key|pass_ticket|uin)$/i
        return !u.username && !u.password && /^https?:$/.test(u.protocol) &&
          ![...u.searchParams.keys(),...new URLSearchParams(u.hash.substring(1)).keys()].some(k => secret.test(k))
      } catch { return false }
    }
    const visibleCopy = root => {
      const excluded = 'form,input,textarea,button,select,option,script,style,template,noscript,svg,canvas,iframe,object,embed,[hidden],[inert],[aria-hidden="true"],[contenteditable]:not([contenteditable="false"])'
      const hidden = e => {
        if (e.matches(excluded) || e.isContentEditable) return true
        const css = getComputedStyle(e)
        if (css.display === 'none' || css.visibility !== 'visible' || css.contentVisibility === 'hidden' ||
            Number(css.opacity) === 0 || css.clipPath === 'inset(100%)' || css.clip === 'rect(0px, 0px, 0px, 0px)') return true
        if (css.display === 'contents') return false
        const box = e.getBoundingClientRect()
        return (box.right + scrollX < 0 || box.bottom + scrollY < 0 ||
          (css.overflowY === 'hidden' || css.overflowY === 'clip') && e.scrollHeight > e.clientHeight + 1 ||
          (css.overflowX === 'hidden' || css.overflowX === 'clip') && !box.width)
      }
      for (let e = root; e; e = e.parentElement) if (hidden(e)) return null
      const copy = document.implementation.createHTMLDocument('').importNode(root,true)
      const nodes = root.querySelectorAll('*'), copies = copy.querySelectorAll('*')
      if (nodes.length !== copies.length || nodes.length > 60000) return null
      for (let i=0; i<nodes.length; i++) {
        if (!copy.contains(copies[i])) continue
        if (hidden(nodes[i]) || nodes[i].matches('details:not([open])')) copies[i].remove()
      }
      return copy
    }
    """
}
