// The real inline editor: React + Lexical. Loaded on demand by the facade in
// ./lazy_inline_editor.js so neither library ships in the initial bundle.
import "../lib/editor/prism_core"
import { createRoot } from "react-dom/client"
import { $getRoot } from "lexical"
import InlineLexicalEditor from "../components/InlineLexicalEditor"

// Re-exported so the facade can answer caret-boundary queries for the editor.
export { selectionBoundary } from "../lib/lexical/selection_boundary"

const DEFAULT_KEY = "creative-inline-editor"

export function createInlineEditor(container, {
  onChange,
  onKeyDown,
  onEnterKey,
  onUploadStateChange, initialContent
} = {}) {
  if (!container) {
    throw new Error("Lexical editor container not found")
  }

  const root = createRoot(container)
  let suppressNextChange = false
  let focusHandler = () => { }
  let editorInstance = null
  let editorReady = false
  let pendingFocus = false
  let currentKey = DEFAULT_KEY
  let currentHtml = ""
  const directUploadUrl = container.dataset.directUploadUrl || null
  const blobUrlTemplate = container.dataset.blobUrlTemplate || null

  const deletedAttachmentsRef = { current: [] }

  function render(html, key = currentKey) {
    currentKey = key
    currentHtml = html ?? ""
    suppressNextChange = true
    editorReady = false
    deletedAttachmentsRef.current = []
    if (container.dataset) {
      container.dataset.editorReady = "false"
    }
    root.render(
      <InlineLexicalEditor
        initialHtml={currentHtml}
        editorKey={currentKey}
        placeholderText={container.dataset.placeholder || null}
        labels={editorLabels(container)}
        // onPromptForLink removed
        onKeyDown={(event, editor) => {
          if (onKeyDown) onKeyDown(event, editor)
        }}
        onEnterKey={onEnterKey}
        onChange={(value) => {
          if (suppressNextChange) {
            suppressNextChange = false
            return
          }
          // value is { html, markdown }; keep currentHtml for the render fallback.
          currentHtml = value?.html ?? ""
          onChange?.(value)
        }}
        onReady={(api) => {
          focusHandler = api?.focus ?? (() => { })
          editorInstance = api?.getEditor?.()
          editorReady = true
          if (container.dataset) {
            container.dataset.editorReady = "true"
          }
          if (pendingFocus) {
            requestAnimationFrame(() => {
              focusHandler()
              pendingFocus = false
            })
          }
        }}
        onUploadStateChange={onUploadStateChange}
        directUploadUrl={directUploadUrl}
        blobUrlTemplate={blobUrlTemplate}
        deletedAttachmentsRef={deletedAttachmentsRef}
      />
    )
  }

  render(...initialRenderArgs(initialContent))

  return {
    load(html, key) {
      render(html ?? "", key)
    },
    reset(key) {
      render("", key)
    },
    focus() {
      pendingFocus = true
      if (editorReady) {
        requestAnimationFrame(() => {
          focusHandler()
          pendingFocus = false
        })
      }
    },
    focusAtStart() {
      pendingFocus = true
      if (editorReady && editorInstance) {
        editorInstance.update(() => {
          const root = $getRoot()
          const firstChild = root.getFirstChild()
          if (firstChild) {
            if (firstChild.selectStart) {
              firstChild.selectStart()
            } else {
              root.selectStart()
            }
          } else {
            root.selectStart()
          }
        })
        requestAnimationFrame(() => {
          focusHandler()
          pendingFocus = false
        })
      }
    },
    destroy() {
      if (container.dataset) {
        delete container.dataset.editorReady
      }
      root.unmount()
    },
    getDeletedAttachments() {
      const ids = Array.from(deletedAttachmentsRef.current || [])
      deletedAttachmentsRef.current = []
      return ids
    }
  }
}

// Content queued by the lazy facade before this module loaded, if any.
function initialRenderArgs(content) {
  return [content?.html ?? "", content?.key]
}

function editorLabels(container) {
  return {
    emoji: container.dataset.emojiLabel,
    headings: [1, 2, 3].map((level) => container.dataset[`heading${level}Label`])
  }
}
