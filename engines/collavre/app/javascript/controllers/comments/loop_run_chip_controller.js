import { Controller } from "@hotwired/stimulus"
import csrfFetch from "../../lib/api/csrf_fetch"
import { applyRowAutomation, automationLabels, loopIcon, loopStateLabel } from "../../components/creative_tree_row_automation"

// Run chip of the chat header: the selected topic's live loop (`🔄 3/10 ·
// @agent`) with pause / resume / restart / stop. It reads the loop from
// /creatives/:id/loop_run and controls it through the run creative's
// trigger_action, and refreshes whenever the creative is re-broadcast (every
// loop write re-broadcasts its creative, see LoopRun).
export default class extends Controller {
    static targets = ["chip", "status", "detail", "action"]

    connect() {
        this.topicId = null
        this.loop = null
        this.requestId = 0
        this.onTopicChange = (event) => this.topicChanged(event.detail || {})
        this.onClosed = () => this.reset()
        this.onCreativeUpdated = (event) => this.creativeUpdated(event.detail || {})
        // Context changes are not re-broadcast to the requester, so their own
        // automation badge refreshes from the loop_run response instead.
        this.onContextsChanged = () => this.refresh()
        this.element.addEventListener("comments--contexts:changed", this.onContextsChanged)
        // Loop actions from the header ⚡ loop status button are not broadcast
        // back either; it announces them (source "status-button").
        this.onLoopChanged = (event) => { if (event.detail?.source !== "run-chip") this.refresh() }
        this.element.addEventListener("collavre:loop-changed", this.onLoopChanged)
        this.element.addEventListener("comments--topics:change", this.onTopicChange)
        this.element.addEventListener("comments-popup:closed", this.onClosed)
        document.addEventListener("creative:updated", this.onCreativeUpdated)
        // comments--popup sets data-creative-id as soon as a chat starts
        // opening, before its topics load.
        this.creativeObserver = new MutationObserver(() => this.chatWillOpen(this.creativeId))
        this.creativeObserver.observe(this.element, { attributes: true, attributeFilter: ["data-creative-id"] })
    }

    disconnect() {
        this.element.removeEventListener("comments--topics:change", this.onTopicChange)
        this.element.removeEventListener("comments-popup:closed", this.onClosed)
        this.element.removeEventListener("comments--contexts:changed", this.onContextsChanged)
        this.element.removeEventListener("collavre:loop-changed", this.onLoopChanged)
        document.removeEventListener("creative:updated", this.onCreativeUpdated)
        this.creativeObserver.disconnect()
    }

    get creativeId() {
        return this.element.dataset.creativeId || null
    }

    get labels() {
        return this.hasChipTarget ? automationLabels(this.chipTarget) : {}
    }

    // Main is the topic of the "all messages" view: comments posted there,
    // /keep included, land in Main.
    // The previous topic's run is dropped first, so its controls cannot act
    // while the new topic loads (or after its load fails). The same topic
    // announced again (comments--topics re-selects it once its topics reload
    // after the chat opens) keeps its run on screen while it refreshes, so the
    // chip does not blink.
    topicChanged({ topicId, mainTopicId }) {
        const nextTopicId = topicId || mainTopicId || null
        if (!this.showingTopic(nextTopicId)) this.show(null)
        this.topicId = nextTopicId
        this.refresh()
    }

    showingTopic(topicId) {
        return topicId != null && String(topicId) === String(this.topicId) &&
            String(this.creativeId) === String(this.creativeIdShown)
    }

    creativeUpdated({ creativeId, originId }) {
        if (!this.topicId) return
        // A linked chat's loops run on its origin (resolved by comments--topics).
        const origin = this.element.dataset.effectiveCreativeId
        const watched = [this.creativeId, origin, this.loop?.creative_id].filter(Boolean).map(String)
        if ([creativeId, originId].some((id) => id != null && watched.includes(String(id)))) this.refresh()
    }

    // A different chat started opening: the previous creative's run (and any
    // pending load) is dropped so its controls cannot act beneath the new chat.
    chatWillOpen(creativeId) {
        if (String(creativeId) !== String(this.creativeIdShown)) this.reset()
    }

    reset() {
        this.topicId = null
        this.creativeIdShown = null
        this.loop = null
        this.requestId += 1
        this.render()
    }

    async refresh() {
        const creativeId = this.creativeId
        const topicId = this.topicId
        const requestId = ++this.requestId
        this.creativeIdShown = creativeId
        if (!creativeId || !topicId) return this.show(null)

        try {
            const response = await fetch(`/creatives/${creativeId}/loop_run?topic_id=${encodeURIComponent(topicId)}`, {
                cache: "no-store",
                headers: { Accept: "application/json" }
            })
            const json = response.ok ? await response.json() : {}
            if (requestId !== this.requestId) return
            this.show(json.loop || null)
            if (response.ok) this.syncRows(creativeId, json.automation ?? null)
        } catch (error) {
            console.error("Failed to load loop run", error)
        }
    }

    // The requester's own rows miss the broadcast of a change they made.
    syncRows(creativeId, automation) {
        document.querySelectorAll(`creative-tree-row[creative-id="${creativeId}"]`)
            .forEach((row) => applyRowAutomation(row, { automation }))
    }

    show(loop) {
        this.loop = loop
        this.render()
    }

    async control(event) {
        const action = event.currentTarget.dataset.loopAction
        const loop = this.loop
        if (!loop || !action) return
        if (action === "stop" && !window.confirm(this.labels.stop_confirm || "Stop this loop?")) return

        try {
            const response = await csrfFetch(`/creatives/${loop.creative_id}/trigger_action`, {
                method: "PATCH",
                headers: { "Content-Type": "application/json", Accept: "application/json" },
                body: JSON.stringify({ action_name: action, topic_id: loop.topic_id })
            })
            if (!response.ok) {
                const json = await response.json().catch(() => ({}))
                window.alert(json.error || this.labels.control_failed || "Could not update the loop.")
            } else {
                this.element.dispatchEvent(new CustomEvent("collavre:loop-changed", { detail: { source: "run-chip" } }))
            }
        } catch (error) {
            console.error(`Failed to ${action} loop`, error)
        }
        await this.refresh()
    }

    render() {
        if (!this.hasChipTarget) return
        const loop = this.loop
        this.chipTarget.hidden = !loop
        if (!loop) return

        const labels = this.labels
        const agent = loop.agent_name ? ` · @${loop.agent_name}` : ""
        this.chipTarget.dataset.state = loop.state
        this.statusTarget.textContent = `${loopIcon(loop.state)} ${loop.iteration}/${loop.max}${agent}`
        this.statusTarget.title = loopStateLabel(labels, loop.state)
        // The chat header already names the creative; only the rule is added.
        this.detailTarget.textContent = loop.rule_title ? `⚡ ${loop.rule_title}` : ""
        const actions = loop.actions || []
        this.actionTargets.forEach((button) => {
            button.hidden = !actions.includes(button.dataset.loopAction)
        })
    }
}
