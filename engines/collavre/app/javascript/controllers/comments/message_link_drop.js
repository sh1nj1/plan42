import { createDragDropRegistry } from '../../lib/dnd/registry'
import { getDragKind, readDragData } from '../../lib/dnd/envelope'
import { getCreativeLabelFromDom } from '../../lib/dnd/creative_label'
import { previewDrop } from '../../lib/dnd/preview'
import { escapeHtmlText } from '../../lib/html_escape'

export function registerMessageLinkDrop(controller) {
  const registry = createDragDropRegistry({ root: controller.formTarget, getKind: getDragKind, readData: readDragData })
  registry.registerDropZone({
    selector: '#new-comment-form', accepts: ['creative', 'topic'], preview: previewDrop, dropEffect: 'copy',
    onDrop: ({ kind, ids, payload }) => {
      if (kind === 'topic') {
        insertTopicLink(controller, ids[0], payload)
      } else {
        controller.insertCreativeLinks(ids.map(id => ({ id, label: getCreativeLabelFromDom(id) || `Creative #${id}` })))
      }
    },
  })
  return registry
}

function insertTopicLink(controller, topicId, { sourceCreativeId, topicName }) {
  if (!/^\d+$/.test(sourceCreativeId) || !/^\d+$/.test(topicId)) return

  const name = String(topicName || '').trim() || controller.element.dataset.topicReferenceText.replace('%{id}', topicId)
  const label = escapeHtmlText(name).replace(/[\r\n]+/g, ' ').replace(/[\\[\]*_`~]/g, '\\$&')
  insertMarkdownLinks(controller, [`[#${label}](/creatives/${sourceCreativeId}?topic_id=${topicId})`], { separateAfter: true })
}

export function insertMarkdownLinks(controller, links, { separateAfter = false } = {}) {
  if (!links.length) return

  const textarea = controller.textareaTarget
  const pos = textarea.selectionStart
  const before = textarea.value.substring(0, pos)
  const after = textarea.value.substring(pos)
  const needsSpace = before.length > 0 && !before.endsWith(' ') && !before.endsWith('\n')
  const trailingSpace = !after || (separateAfter && !/^\s/.test(after)) ? ' ' : ''
  const inserted = `${needsSpace ? ' ' : ''}${links.join(' ')}${trailingSpace}`
  textarea.value = `${before}${inserted}${after}`
  const cursor = pos + inserted.length
  textarea.setSelectionRange(cursor, cursor)
  textarea.dispatchEvent(new Event('input', { bubbles: true }))
  controller.focusTextarea({ explicit: true })
}
