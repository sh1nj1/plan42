export function toggleSelectionFromMessage(event, target) {
  const content = target.closest('.comment-content')
  if (!content || event.defaultPrevented) return
  if (target.closest('a, button, input, label, select, textarea, summary, img, audio, video, [contenteditable], [role="button"], [role="link"]')) return

  const selection = window.getSelection()
  if (selection && !selection.isCollapsed) return

  content.closest('.comment-item')?.querySelector('.comment-select-checkbox')?.click()
}
