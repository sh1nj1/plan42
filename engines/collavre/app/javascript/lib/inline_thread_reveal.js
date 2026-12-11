// A link to a comment of an inline thread (a notification). The comment waits
// in its message's hidden store, so following the link marks it
// (controllers/comments/comment_highlight) and its message — the
// inline-threads controller — opens the thread it is in and shows it: at
// once, or when the message has rendered.

const FLASH_MS = 2000

export function markLinked(comment) {
  comment.dataset.reveal = 'true'
  comment.dispatchEvent(new CustomEvent('inline-thread:reveal', { bubbles: true }))
}

// Installed on the inline-threads controller: the action of the event above,
// and the last step of every decoration.
function revealLinked() {
  const comment = this.commentTargets.find(candidate => candidate.dataset.reveal === 'true')
  if (!comment || !this.blocks) return

  delete comment.dataset.reveal
  const block = this.blockOf(comment)
  // A thread whose block is gone is already shown, among the detached ones.
  if (block) this.openPanel(block)
  comment.scrollIntoView({ behavior: 'auto', block: 'center' })
  comment.classList.add('highlight-flash')
  window.setTimeout(() => comment.classList.remove('highlight-flash'), FLASH_MS)
}

export function installThreadReveal(controller) {
  controller.prototype.revealLinked = revealLinked
  return controller
}
