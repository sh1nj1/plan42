// Fence-language normalization. Pure string mapping with no highlighter
// imports, so the eagerly loaded markdown renderer can label code blocks
// without pulling Prism / highlight.js into the initial bundle.

// Canonicalize fence aliases to the Prism grammar name. highlight.js uses a few
// different names (xml↔markup, shell↔bash) so detection results are mapped too.
export const FENCE_ALIAS = {
  rb: "ruby",
  py: "python",
  yml: "yaml",
  sh: "bash",
  shell: "bash",
  zsh: "bash",
  ts: "typescript",
  js: "javascript",
  jsx: "javascript",
  tsx: "typescript",
  html: "markup",
  htm: "markup",
  xml: "markup",
  golang: "go"
}

export function normalizeFenceLang(lang) {
  if (!lang) return ""
  const l = String(lang).trim().toLowerCase()
  if (!/^[\w+-]+$/.test(l)) return ""
  return FENCE_ALIAS[l] || l
}
