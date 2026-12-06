// Code highlighting for rendered markdown and creative descriptions. Loaded on
// demand by ./markdown.js (see loadCodeHighlighter) so Prism and highlight.js
// stay out of the initial bundle.
//
// Prism syntax highlighting for ALL rendered code blocks. The Lexical editor
// highlights code with Prism (@lexical/code) and tags each token with a
// `lexical-token-*` class (see lib/editor/code_token_theme.js). Every other
// surface that renders a fenced block — the rendered creative description, the
// markdown-mode preview, and chat/comments — tokenizes with the SAME Prism
// instance, the SAME language components @lexical/code loads, and the SAME
// token→class map, so a code block looks identical everywhere. The shared
// code_languages module below registers the extra grammars @lexical/code omits
// (ruby, bash, …) on the same Prism singleton and resolves each block's language
// identically to the editor, so the tokenizers stay aligned.
import '../editor/prism_core'
import Prism from 'prismjs'
import 'prismjs/components/prism-clike'
import 'prismjs/components/prism-javascript'
import 'prismjs/components/prism-markup'
import 'prismjs/components/prism-markdown'
import 'prismjs/components/prism-c'
import 'prismjs/components/prism-css'
import 'prismjs/components/prism-objectivec'
import 'prismjs/components/prism-sql'
import 'prismjs/components/prism-powershell'
import 'prismjs/components/prism-python'
import 'prismjs/components/prism-rust'
import 'prismjs/components/prism-swift'
import 'prismjs/components/prism-typescript'
import 'prismjs/components/prism-java'
import 'prismjs/components/prism-cpp'
import { CODE_TOKEN_THEME } from '../editor/code_token_theme'
import { detectCodeLanguage, normalizeFenceLang } from '../editor/code_languages'
import { escapeHtmlText as escapeHtml } from '../html_escape'

// We tokenize manually; stop Prism from auto-highlighting `code[class*=language-]`
// on DOMContentLoaded (which would double-process comment code blocks).
Prism.manual = true

// Resolve a block's language the same way the editor does: an explicit label is
// honored verbatim, only genuinely unlabeled blocks are content-detected.
export function resolveCodeLanguage(code, lang) {
  return lang ? normalizeFenceLang(lang) : detectCodeLanguage(code, '')
}

function wrapToken(text, type) {
  const cls = type ? CODE_TOKEN_THEME[type] : undefined
  if (!cls) return escapeHtml(text)
  // Mirror @lexical/code, which splits a token's text on newlines/tabs into
  // separate highlight nodes (the whitespace between them carries no token
  // class), so the rendered span structure matches the editor exactly — not
  // just the colors.
  return text
    .split(/(\n|\t)/)
    .map((piece) =>
      piece === '\n' || piece === '\t' || piece === ''
        ? escapeHtml(piece)
        : `<span class="${cls}">${escapeHtml(piece)}</span>`
    )
    .join('')
}

// Flatten a Prism token stream into `lexical-token-*` span HTML, mirroring how
// @lexical/code's registerCodeHighlighting assigns exactly ONE class (the
// nearest enclosing token type) to each leaf text node. `type` is the enclosing
// token type handed down to bare string leaves, so the rendered view tokenizes
// and classes identically to the editor.
function tokensToLexicalHtml(tokens, type) {
  let html = ''
  for (const token of tokens) {
    if (typeof token === 'string') {
      html += wrapToken(token, type)
    } else if (typeof token.content === 'string') {
      const leafType = token.type === 'prefix' && typeof token.alias === 'string'
        ? token.alias
        : token.type
      html += wrapToken(token.content, leafType)
    } else if (Array.isArray(token.content)) {
      html += tokensToLexicalHtml(token.content, token.type === 'unchanged' ? undefined : token.type)
    }
  }
  return html
}

export function highlightCode(code, lang) {
  // No grammar (unlabeled / unsupported language) → render as plaintext rather
  // than forcing JavaScript, so a block we can't confidently classify isn't
  // mis-colored as JS.
  const grammar = lang ? Prism.languages[lang] : null
  if (!grammar) return escapeHtml(code)
  return tokensToLexicalHtml(Prism.tokenize(code, grammar), undefined)
}
