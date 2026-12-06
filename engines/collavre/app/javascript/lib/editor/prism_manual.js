// Opt Prism out of auto-highlighting the whole page. Prism reads
// `window.Prism.manual` once, when it first evaluates, and otherwise schedules
// `highlightAll()` on the next frame. Prism now arrives in a lazily loaded chunk
// (the inline editor or the markdown code highlighter, whichever loads first),
// so the flag must already be set before either evaluates: import this module
// ahead of anything that imports `prismjs`.
window.Prism = window.Prism || {}
window.Prism.manual = true
