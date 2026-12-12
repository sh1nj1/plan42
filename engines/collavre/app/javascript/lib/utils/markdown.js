import { marked } from 'marked'
import DOMPurify from 'dompurify'
import { addTableDownloadButtons } from './table_download'

// Syntax highlighting for ALL rendered code blocks lives in ./code_highlighter
// (Prism + highlight.js), shared token-for-token with the Lexical editor. It is
// large, so it is loaded on demand: the first time a code block is rendered (or
// the inline editor starts) we import it, and blocks rendered before it arrives
// are emitted as escaped plain code marked `data-highlight-pending`, then
// highlighted in place once the module loads. After that, rendering is
// synchronous and produces exactly the markup it always did.
import '../editor/prism_manual'
import { escapeHtmlText } from '../html_escape'
import { normalizeFenceLang } from '../editor/code_fence_lang'

let highlighter = null
let highlighterPromise = null

export function loadCodeHighlighter() {
  if (!highlighterPromise) {
    highlighterPromise = import('./code_highlighter').then((module) => {
      highlighter = module
      return module
    }, (error) => {
      highlighterPromise = null
      throw error
    })
  }
  return highlighterPromise
}

function whenHighlighterLoaded(callback) {
  return loadCodeHighlighter().then(callback, (error) => {
    console.warn('Code highlighter failed to load:', error)
  })
}

// Warm the highlighter without rendering anything (e.g. when editing starts, so
// markdown rendered for the editor is fully highlighted).
export function prefetchCodeHighlighter() {
  return whenHighlighterLoaded(() => {})
}

// Sanitize language identifier to prevent class attribute injection
function sanitizeLang(lang) {
  if (!lang) return ''
  return lang.replace(/[^a-zA-Z0-9_-]/g, '')
}

// `breaks: true` so a single newline renders as <br> (GitHub/Slack style),
// matching the canonical markdown_source where consecutive rich-editor lines are
// stored one-per-line instead of separated by a blank line. Applies app-wide
// (creative descriptions and comments) so a line break always means a line break.
marked.use({ breaks: true })

// Custom renderer for code blocks with syntax highlighting + mermaid
marked.use({
  renderer: {
    code({ text, lang }) {
      const safeLang = sanitizeLang(lang)
      if (safeLang === 'mermaid') {
        const escaped = text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
        return `<div class="mermaid-chart">${escaped}</div>`
      }
      // Highlight with the SAME Prism engine + `lexical-token-*` classes the
      // editor and rendered creative description use (see code_highlighter.js highlightCode),
      // so a fenced block is colored identically across the markdown-mode preview,
      // chat/comments, the editor, and the rendered creative — one engine, one
      // palette. An explicit fence language is honored verbatim (matching the
      // editor); only genuinely unlabeled blocks are content-detected.
      if (!highlighter) return pendingCodeBlock(text, safeLang)
      const resolved = highlighter.resolveCodeLanguage(text, safeLang)
      return codeBlockHtml(resolved, '', highlighter.highlightCode(text, resolved))
    }
  }
})

function codeBlockHtml(lang, codeAttrs, body) {
  const langAttr = lang ? ` lang="${lang}"` : ''
  const codeClass = lang ? ` class="language-${lang}"` : ''
  return `<pre${langAttr}><code${codeClass}${codeAttrs}>${body}</code></pre>`
}

// Placeholder for a block rendered before the highlighter has loaded: the
// explicit fence language is kept, content detection waits for the module.
function pendingCodeBlock(text, lang) {
  whenHighlighterLoaded(() => highlightPendingBlocks(document))
  return codeBlockHtml(normalizeFenceLang(lang), ' data-highlight-pending="true"', escapeHtmlText(text))
}

// Finish blocks emitted by pendingCodeBlock: resolve the language exactly as the
// renderer would have (detecting unlabeled blocks) and highlight in place.
function highlightPendingBlocks(root) {
  root.querySelectorAll('pre code[data-highlight-pending]').forEach((code) => {
    const pre = code.closest('pre')
    const cursor = code.querySelector('.streaming-cursor')
    cursor?.remove()
    const text = code.textContent
    const resolved = highlighter.resolveCodeLanguage(text, pre.getAttribute('lang'))
    if (resolved) {
      pre.setAttribute('lang', resolved)
      code.className = `language-${resolved}`
    }
    code.innerHTML = sanitize(highlighter.highlightCode(text, resolved))
    if (cursor) code.append(cursor)
    code.removeAttribute('data-highlight-pending')
  })
}

// Allow the shared Prism `lexical-token-*` span classes through DOMPurify
DOMPurify.addHook('uponSanitizeAttribute', (node, data) => {
  if (node.tagName === 'SPAN' && data.attrName === 'class') {
    const classes = data.attrValue.split(/\s+/)
    // `lexical-token-*` is the single token-class family every surface now emits
    // (editor, rendered creative, markdown preview, comments) so they highlight
    // identically.
    const safe = classes.filter(c => c.startsWith('lexical-token-'))
    if (safe.length > 0) {
      data.attrValue = safe.join(' ')
      data.forceKeepAttr = true
    }
  }
  // Allow language-* classes on code elements (the language hint Prism reads)
  if (node.tagName === 'CODE' && data.attrName === 'class') {
    const classes = data.attrValue.split(/\s+/)
    const safe = classes.filter(c => c.startsWith('language-'))
    if (safe.length > 0) {
      data.attrValue = safe.join(' ')
      data.forceKeepAttr = true
    }
  }
  // Allow mermaid-chart class on div elements
  if (node.tagName === 'DIV' && data.attrName === 'class') {
    const classes = data.attrValue.split(/\s+/)
    if (classes.includes('mermaid-chart')) {
      data.attrValue = 'mermaid-chart'
      data.forceKeepAttr = true
    }
  }
})

const PURIFY_CONFIG = {
  ADD_ATTR: ['class'],
  FORBID_ATTR: ['data-action', 'data-controller'],
  ADD_TAGS: ['span']
}

function sanitize(html) {
  return DOMPurify.sanitize(html, PURIFY_CONFIG)
}

export function renderMarkdown(html) {
  return sanitize(marked.parse(html))
}

// A gateway path is relative to its filesystem. The browser would send it to
// Collavre as an app route. Keep it readable as text in existing replies too.
function localFileReference(value) {
  return /^(?:file:|sandbox:|[a-zA-Z]:[\\/]|~[\\/]|\/(?:Users|home|root|mnt|tmp|private|var|workspace|workspaces|opt)(?:\/|$))/.test(value)
}

export function renderCommentMarkdown(text) {
  const content = text || ''
  const useBlock = content.includes('\n') || content.includes('```')
  const html = useBlock ? marked.parse(content) : marked.parseInline(content)
  const template = document.createElement('template')
  template.content.append(DOMPurify.sanitize(html.trim(), { ...PURIFY_CONFIG, RETURN_DOM_FRAGMENT: true }))
  template.content.querySelectorAll('a[href], img').forEach((element) => {
    const isImage = element.tagName === 'IMG'
    const url = element.getAttribute(isImage ? 'src' : 'href')
    if (url === null || localFileReference(url)) {
      if (isImage) {
        element.replaceWith(document.createTextNode(element.alt))
      } else {
        element.removeAttribute('href')
      }
    }
  })
  return template.innerHTML
}

// Re-tokenize server-rendered creative description code blocks with Prism.
//
// Creative descriptions are rendered server-side by commonmarker. We disable its
// built-in syntect highlighter (which bakes a fixed dark theme inline), so the
// stored HTML arrives as plain `<pre lang="ruby"><code>raw source</code></pre>`.
// This pass re-tokenizes that source with the SAME Prism instance, language set,
// and `lexical-token-*` token classes the editor uses, so edit mode and rendered
// mode are colored token-for-token identically (not just the same palette) and
// follow the light/dark theme via the shared `--syntax-*` variables.
//
// Reading `textContent` (not innerHTML) means legacy descriptions whose stored
// HTML still carries baked-in inline-styled spans get re-highlighted too — no
// data migration needed. Idempotent via the `data-hljs-highlighted` marker.
export function highlightCodeBlocks(container) {
  if (!container) return
  if (!container.querySelector('pre code:not([data-hljs-highlighted])')) return
  if (!highlighter) return whenHighlighterLoaded(() => highlightCodeBlocks(container))
  const blocks = container.querySelectorAll('pre code:not([data-hljs-highlighted])')
  blocks.forEach((code) => {
    const pre = code.closest('pre')
    let lang = sanitizeLang(pre && pre.getAttribute('lang'))
    if (!lang) {
      const match = /(?:^|\s)language-([\w-]+)/.exec(code.className || '')
      if (match) lang = sanitizeLang(match[1])
    }
    // Resolve the language the same way the editor does. In the rendered view the
    // language always comes from the stored source (a real fence / <pre lang>), so
    // an explicit label is honored verbatim — including "javascript" — exactly as
    // the editor honors an import-resolved language. Only genuinely unlabeled
    // blocks are content-detected. This keeps edit and view in lock-step; without
    // it the view would re-detect an explicit ```javascript to ruby while the
    // editor honored javascript, and the two would disagree.
    const resolved = highlighter.resolveCodeLanguage(code.textContent, lang)
    // Build the markup ourselves with escaped text and only `lexical-token-*`
    // classes, then sanitize as defense-in-depth (DOMPurify keeps those spans
    // via the class hook and neutralizes anything unexpected).
    code.innerHTML = sanitize(highlighter.highlightCode(code.textContent, resolved))
    code.dataset.hljsHighlighted = 'true'
    // Drop any baked-in inline background (e.g. syntect's dark `<pre style=…>`)
    // so the theme-aware --color-code-bg from code_highlight.css wins.
    if (pre) pre.removeAttribute('style')
  })
}

// Lazy-load mermaid and render diagrams in a container
let mermaidReady = false

export async function renderMermaidDiagrams(container) {
  const charts = container.querySelectorAll('.mermaid-chart:not([data-processed])')
  if (charts.length === 0) return
  const { default: mermaid } = await import('mermaid')
  if (!mermaidReady) {
    mermaid.initialize({ startOnLoad: false, securityLevel: 'strict' })
    mermaidReady = true
  }
  try {
    await mermaid.run({ nodes: Array.from(charts) })
  } catch (e) {
    console.warn('Mermaid rendering failed:', e)
  }
}

export function renderMarkdownInContainer(container) {
  container.querySelectorAll('.comment-content').forEach((element) => {
    if (element.dataset.rendered === 'true') return
    element.innerHTML = renderCommentMarkdown(element.textContent)
    element.dataset.rendered = 'true'
    addTableDownloadButtons(element)
  })
  renderMermaidDiagrams(container)
}
