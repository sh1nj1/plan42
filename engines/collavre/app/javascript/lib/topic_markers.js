import { escapeHtmlAttribute } from './html_escape'
import { automationLabels } from '../components/creative_tree_row_automation'

// Markup shared by the topic chips (comments--topics) and the topic list popup
// (topic-list).
//
// A topic whose loop is in progress shows ⚡ in place of its "#". The server
// sends the loop as `topic.loop` ({ state, source }, null once it finished)
// with the topic list and as TopicsChannel "updated" broadcasts (see LoopRun).

const ACTIVE_STATES = new Set(['running', 'pending_verification'])

// `element` sits inside the chat popup, whose data-automation-labels name the
// loop states (see CommentsHelper#automation_labels).
export function topicMarkerHtml(topic, element) {
    const state = topic?.loop?.state
    if (!state) return '#'

    const title = escapeHtmlAttribute(String(automationLabels(element).states?.[state] || state))
    const active = ACTIVE_STATES.has(state) ? ' topic-loop-marker--active' : ''
    return `<span class="topic-loop-marker${active}" data-state="${escapeHtmlAttribute(state)}" role="img" title="${title}" aria-label="${title}">⚡</span>`
}

// A loop broadcast that keeps the topic's loop state (each iteration writes
// the loop) changes nothing on screen.
export function unchangedLoopUpdate(topic, update) {
    const keys = Object.keys(update)
    if (keys.some(key => key !== 'id' && key !== 'loop') || !keys.includes('loop')) return false

    const [a, b] = [topic.loop, update.loop]
    return (a?.state || null) === (b?.state || null) && (a?.source || null) === (b?.source || null)
}

// Merges a topic broadcast into whichever list (active or archived) holds the
// topic. False when no list holds it or the update changes nothing on screen.
export function mergeListedTopic(lists, update) {
    for (const list of lists) {
        const index = list.findIndex(t => String(t.id) === String(update.id))
        if (index === -1) continue
        if (unchangedLoopUpdate(list[index], update)) return false

        list[index] = { ...list[index], ...update }
        return true
    }
    return false
}

export function topicUnreadBadgeHtml(topic) {
    return topic.unread_count > 0 ? `<span class="topic-unread-badge">${Number(topic.unread_count)}</span>` : ''
}
