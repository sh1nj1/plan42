import DOMPurify from 'dompurify'
import { escapeHtmlText } from '../../../lib/html_escape'
import { archivedTopicControls } from './reserved_topic_deletion'
import { topicMarkerHtml, topicUnreadBadgeHtml } from '../../../lib/topic_markers'

// HTML for the topic strip. Every builder reads the topics controller's state
// but never writes it, so renderTopics() stays the single place the strip is
// swapped in and the creative it belongs to is recorded.
//
// Template literals keep the exact whitespace the controller has always
// emitted: chip text nodes include it, and callers compare against it.

export const ICON_ARCHIVE = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="3" width="20" height="5" rx="1"/><path d="M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8"/><path d="M10 12h4"/></svg>`
export const ICON_RESTORE = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7v6h6"/><path d="M21 17a9 9 0 0 0-9-9 9 9 0 0 0-6.69 3L3 13"/></svg>`

export function escapeAttr(str) {
    if (!str) return ''
    return str.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/'/g, '&#39;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
}

// When topicId is given the avatar doubles as the release control: clicking it
// unassigns the agent from the topic. Pass null to render it as a plain badge
// (viewers who cannot manage topics).
export function agentAvatarHtml(controller, agent, topicId = null) {
    const size = 16
    const releasable = topicId !== null && topicId !== undefined
    const title = releasable
        ? controller._i18n('agent_assigned_title').replace('%{name}', agent.name)
        : agent.name
    const releaseAttrs = releasable
        ? ` data-action="click->comments--topics#clearTopicPrimaryAgent" data-id="${escapeAttr(String(topicId))}" role="button"`
        : ''
    let html = `<span class="avatar-wrapper topic-agent-avatar-wrapper${releasable ? ' topic-agent-avatar-releasable' : ''}"${releaseAttrs} style="width:${size}px;height:${size}px;" title="${escapeAttr(title)}">`
    html += `<img src="${escapeAttr(agent.avatar_url)}" alt="" width="${size}" height="${size}" class="topic-agent-avatar" style="border-radius:50%;vertical-align:middle;">`
    if (agent.default_avatar) {
        html += `<span class="avatar-initial">${escapeAttr(agent.initial)}</span>`
    }
    html += `</span>`
    return html
}

export function topicChipButtonsHtml(controller, topic, canManage) {
    if (!canManage || topic.read_only) return ''

    const isMainTopic = controller.mainTopicId && String(topic.id) === String(controller.mainTopicId)
    let s = ''
    if (!isMainTopic) s += `<button class="archive-topic-btn" data-action="click->comments--topics#archiveTopic" data-id="${escapeAttr(String(topic.id))}" title="Archive">${ICON_ARCHIVE}</button>`
    s += `<button class="delete-topic-btn" data-action="click->comments--topics#deleteTopic" data-id="${escapeAttr(String(topic.id))}">&times;</button>`
    return s
}

function cronBadgeHtml(topic) {
    if (!topic.cron_badge_html) return ''
    return DOMPurify.sanitize(topic.cron_badge_html, { FORBID_TAGS: ['style'], FORBID_ATTR: ['style'] })
}

export function topicChipHtml(controller, topic, { canManage, canSetPrimaryAgent }) {
    const isActive = String(controller.currentTopicId) === String(topic.id) ? 'active' : ''
    const reorderable = canManage && !topic.read_only
    // agent_locked marks a live agent session topic, whose primary agent is
    // session identity rather than a routing pin — the server refuses to
    // change it, so the avatar must not offer to release it.
    const releasableTopicId = canSetPrimaryAgent && !topic.agent_locked ? topic.id : null
    const agentAvatar = topic.primary_agent
        ? agentAvatarHtml(controller, topic.primary_agent, releasableTopicId)
        : ''
    const branchIcon = topic.source_topic_id ? '<span class="topic-branch-icon" title="Branched">↗</span>' : ''
    const unreadBadge = topicUnreadBadgeHtml(topic)
    const cronBadge = cronBadgeHtml(topic)
    const s = `<span class="topic-tag topic-drop-target ${isActive}" draggable="true" data-topic-reorderable="${reorderable}"
                          data-action="click->comments--topics#select" data-dnd-read-only="${!!topic.read_only}"
                          data-id="${escapeAttr(String(topic.id))}"${topic.source_topic_id ? ` data-source-topic-id="${escapeAttr(String(topic.source_topic_id))}"` : ''}>
                        ${agentAvatar}${branchIcon}${topicMarkerHtml(topic, controller.listTarget)}<span class="topic-drag-label">${escapeHtmlText(topic.display_name || topic.name || "")}</span>${cronBadge}${unreadBadge}`
    return s + topicChipButtonsHtml(controller, topic, canManage) + `</span>`
}

export function archivedTopicChipHtml(controller, topic, canManage) {
    const isActive = String(controller.currentTopicId) === String(topic.id) ? ' active' : ''
    const hasNew = controller.archivedWithNewMessages.has(String(topic.id)) ? ' has-new-messages' : ''
    const unreadBadge = topicUnreadBadgeHtml(topic)
    const cronBadge = cronBadgeHtml(topic)
    return `<span class="topic-tag topic-archived${isActive}${hasNew}" draggable="true"
                                   data-action="click->comments--topics#select"
                                   data-id="${escapeAttr(String(topic.id))}">
                              ${topicMarkerHtml(topic, controller.listTarget)}<span class="topic-drag-label">${escapeHtmlText(topic.name || "")}</span>${cronBadge}${unreadBadge}
                              ${archivedTopicControls(controller, topic, canManage, ICON_RESTORE)}
                             </span>`
}

export function archivedSectionHtml(controller, canManage) {
    const archivedTopics = controller.archivedTopics
    if (!archivedTopics || archivedTopics.length === 0) return ''

    // Badges are re-applied from state on every render because innerHTML
    // wipes the classes set by handleNewMessage.
    const toggleBadge = controller.archivedWithNewMessages.size > 0 ? ' has-new-messages' : ''
    let html = `<span class="topic-archived-toggle${toggleBadge}" data-action="click->comments--topics#toggleArchivedTopics">
                      ${ICON_ARCHIVE} ${archivedTopics.length}
                     </span>`
    if (controller.showingArchived) {
        archivedTopics.forEach(topic => {
            html += archivedTopicChipHtml(controller, topic, canManage)
        })
    }
    return html
}

export function allMessagesLabel(controller) {
    return controller.element.dataset.topicMainText || 'All Messages'
}

export function topicStripHtml(controller, topics, { canManage, canSetPrimaryAgent }) {
    const label = allMessagesLabel(controller)
    const mainTopicId = controller.mainTopicId
    const mainTopic = mainTopicId ? topics.find(t => String(t.id) === String(mainTopicId)) : null
    const otherTopics = topics.filter(t => !mainTopic || String(t.id) !== String(mainTopicId))
    const chipOptions = { canManage, canSetPrimaryAgent }

    let html = ''
    if (mainTopic) html += topicChipHtml(controller, mainTopic, chipOptions)
    otherTopics.forEach(topic => { html += topicChipHtml(controller, topic, chipOptions) })

    html += `<span class="topic-tag topic-drop-target topic-all-messages ${controller.currentTopicId ? '' : 'active'}"
                      data-action="click->comments--topics#select"
                      data-id="">📋 ${escapeHtmlText(label)}</span>`

    return html + archivedSectionHtml(controller, canManage)
}

export function addTopicButtonHtml() {
    return `<button class="add-topic-btn" data-action="click->comments--topics#showInput">+</button>`
}

export function newTopicInputHtml(placeholder) {
    return `<input type="text" class="topic-input" placeholder="${escapeAttr(placeholder)}"
                                  data-action="keydown->comments--topics#handleInputKey blur->comments--topics#resetInput"
                                  data-comments--topics-target="input">`
}

export function topicEditInputHtml(currentName, topicId) {
    return `<input type="text" class="topic-edit-input" value="${escapeAttr(currentName)}"
                              data-action="keydown->comments--topics#handleEditKey blur->comments--topics#cancelEdit"
                              data-topic-id="${escapeAttr(String(topicId))}">`
}

export function topicListModalHtml(placeholder) {
    return `
          <button type="button" class="popup-close-btn" data-topic-list-target="close">&times;</button>
          <input type="text" class="shared-input-surface" style="width:100%;margin-bottom:0.5em;"
            placeholder="${escapeAttr(placeholder)}"
            data-topic-list-target="input">
          <ul class="common-popup-list" data-popup-list data-topic-list-target="list"></ul>
        `
}
