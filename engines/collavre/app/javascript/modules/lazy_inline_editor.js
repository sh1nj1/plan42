// Lazy facade over the React + Lexical inline editor.
//
// React, react-dom, Lexical and the code highlighters are large and only needed
// once the user actually edits a creative, so they live in a separate chunk
// (./lexical_inline_editor.jsx) fetched with a dynamic import. This facade
// keeps the editor's synchronous API so callers need no changes:
//   - load/reset before the chunk arrives are queued (only the latest wins) and
//     trigger the import; focus/focusAtStart are queued and delegated on mount.
//   - getDeletedAttachments() is [] and selectionBoundary() reports no boundary
//     until the real editor exists.
//   - destroy() unmounts a mounted editor, or cancels a mount still in flight.
// `container.dataset.editorReady` stays "false" until the real editor is ready.
//
// The chunk is also prefetched on intent: the first time the pointer or focus
// enters a writable tree row, which is what a user does right before editing.
// The markdown code highlighter is warmed at the same moments so markdown the
// editor renders (preview, markdown → rich switch) is highlighted synchronously.

import { prefetchCodeHighlighter } from "../lib/utils/markdown"

const INTENT_EVENTS = ["pointerover", "focusin"]
const INTENT_SELECTOR = "creative-tree-row[can-write]"
const NO_BOUNDARY = Object.freeze({ atStart: false, atEnd: false })

let editorModulePromise = null

export function loadInlineEditorModule() {
  if (!editorModulePromise) {
    prefetchCodeHighlighter()
    editorModulePromise = import("./lexical_inline_editor").catch((error) => {
      // Forget the failure so the next edit can retry the download.
      editorModulePromise = null
      throw error
    })
  }
  return editorModulePromise
}

function logLoadError(error) {
  console.error("Inline editor failed to load", error)
}

function prefetchOnIntent(doc) {
  const stop = () => INTENT_EVENTS.forEach((type) => doc.removeEventListener(type, onIntent, true))
  function onIntent(event) {
    if (!event.target?.closest?.(INTENT_SELECTOR)) return
    stop()
    loadInlineEditorModule().catch(logLoadError)
  }
  INTENT_EVENTS.forEach((type) => doc.addEventListener(type, onIntent, true))
  return stop
}

function mount(session, editorModule) {
  if (session.destroyed) return
  session.module = editorModule
  session.real = editorModule.createInlineEditor(session.container, {
    ...session.options,
    initialContent: session.content
  })
  session.content = null
  if (session.focus) session.real[session.focus]()
  session.focus = null
}

function requestMount(session) {
  if (session.requested || session.destroyed) return
  session.requested = true
  session.stopIntent()
  loadInlineEditorModule()
    .then((editorModule) => mount(session, editorModule))
    .catch((error) => {
      session.requested = false
      logLoadError(error)
    })
}

function queueContent(session, html, key) {
  if (session.real) return session.real.load(html, key)
  session.content = { html, key }
  requestMount(session)
}

function queueFocus(session, method) {
  if (session.real) return session.real[method]()
  session.focus = method
  requestMount(session)
}

function destroySession(session) {
  session.destroyed = true
  session.stopIntent()
  if (session.real) {
    session.real.destroy()
    session.real = null
  } else {
    delete session.container.dataset.editorReady
  }
}

export function createInlineEditor(container, options = {}) {
  if (!container) {
    throw new Error("Lexical editor container not found")
  }

  const session = { container, options, real: null, module: null, content: null, focus: null, requested: false, destroyed: false }
  container.dataset.editorReady = "false"
  session.stopIntent = prefetchOnIntent(container.ownerDocument)

  return {
    load: (html, key) => queueContent(session, html ?? "", key),
    reset: (key) => queueContent(session, "", key),
    focus: () => queueFocus(session, "focus"),
    focusAtStart: () => queueFocus(session, "focusAtStart"),
    destroy: () => destroySession(session),
    getDeletedAttachments: () => session.real?.getDeletedAttachments() ?? [],
    selectionBoundary: (editor) => session.module?.selectionBoundary(editor) ?? NO_BOUNDARY
  }
}
