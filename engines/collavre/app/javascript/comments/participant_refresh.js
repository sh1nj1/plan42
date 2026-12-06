const REFRESH_INTERVAL = 60000
const MAX_TIMEOUT = 2 ** 31 - 1

export default class ParticipantRefresh {
  // The participant endpoint supplies liveness and quota updates independently
  // of the chat presence stream.
  start(reload) {
    this.stop()
    this.interval = setInterval(reload, REFRESH_INTERVAL)
  }

  stop() {
    clearInterval(this.interval)
    this.clearDeadline()
  }

  clearDeadline() {
    clearTimeout(this.deadline)
  }

  scheduleDeadline(users, repaint) {
    this.clearDeadline()
    const now = Date.now()
    const deadlines = users
      .filter(user => user.ai_user && user.agent_quota && !user.agent_quota.exhausted)
      .map(user => Date.parse(user.agent_quota.retry_at))
      .filter(deadline => deadline > now)
    const nextDeadline = Math.min(...deadlines)
    if (!Number.isFinite(nextDeadline)) return

    this.deadline = setTimeout(() => {
      repaint()
      this.scheduleDeadline(users, repaint)
    }, Math.min(nextDeadline - now, MAX_TIMEOUT))
  }
}
