import { TRIGGER_SELECTOR } from '../../lib/quote_trigger'

export function toggleSelectionFromMessage(event, target) {
  const content = target.closest('.comment-content')
  if (!content || event.defaultPrevented || target.closest(TRIGGER_SELECTOR)) return
  if (target.closest('a, button, input, label, select, textarea, summary, img, audio, video, [contenteditable], [role="button"], [role="link"]')) return

  const selection = window.getSelection()
  if (selection && !selection.isCollapsed) return

  content.closest('.comment-item')?.querySelector('.comment-select-checkbox')?.click()
}

export function checkboxesInTextSelection(list, selection) {
  if (!selection?.rangeCount || selection.isCollapsed) return []
  if (!selection.toString().trim()) return []

  const range = selection.getRangeAt(0)
  return Array.from(list.querySelectorAll('.comment-select-checkbox')).filter((checkbox) => {
    const content = checkbox.closest('.comment-item')?.querySelector('.comment-content')
    return !checkbox.checked && content && range.intersectsNode(content)
  })
}

export function setMessageSelection(checkbox, selection) {
  if (checkbox.checked) {
    selection.add(checkbox.value)
  } else {
    selection.delete(checkbox.value)
  }

  const item = checkbox.closest('.comment-item')
  if (!item) return

  item.classList.toggle('selected-for-move', checkbox.checked)
  if (checkbox.checked) {
    item.draggable = true
  } else {
    item.removeAttribute('draggable')
  }
}
