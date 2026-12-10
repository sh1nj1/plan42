import { markLinked } from '../../lib/inline_thread_reveal'
import { applyPendingQuoteSource } from '../../lib/quote_source_highlight'

export function highlightComment(commentId) {
  const comment = document.getElementById(`comment_${commentId}`)
  if (!comment) return
  this.prevMsgNavigator?.notifyProgrammaticScroll()
  if (comment.classList.contains('inline-thread-comment')) return markLinked(comment)

  comment.scrollIntoView({ behavior: 'auto', block: 'center' })
  comment.classList.add('highlight-flash')
  comment.dataset.highlighted = 'true'
  window.setTimeout(() => comment.classList.remove('highlight-flash'), 2000)
  applyPendingQuoteSource(document, window, commentId)
}
