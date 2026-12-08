import { Controller } from "@hotwired/stimulus"
import { createSubscription } from "../../services/cable"
import { invalidateCreativeTree } from '../../lib/creative_tree_invalidation'
import PopupToggleGuard from '../../lib/popup_toggle_guard'
import TopicSelectionRestoreState from './topics/selection_restore_state'
import ReloadTopicSelection from './topics/reload_topic_selection'
import LastTopicSave, { saveLastTopicWithTimeout } from './topics/last_topic_save'
import LastTopicSaveOrderState from './topics/save_order_state'
import LastTopicSelfEchoState from './topics/self_echo_state'
import SelfEchoClaims from './topics/self_echo_claims'
import SelfEchoOrdering, { isLastTopicSaveFromThisTab } from './topics/self_echo_ordering'
import { topicStripHtml } from './topics/topic_chip_html'
import { captureCronMessageDrafts, restoreCronMessageDrafts } from './topics/cron_message_drafts'
import * as unread from './topics/unread_counts'
import * as scroll from './topics/topic_scroll'
import * as dragDrop from './topics/topic_drag_drop'
import * as mutations from './topics/topic_mutation_actions'
import * as creation from './topics/topic_creation_actions'
import * as topicListPopup from './topics/topic_list_popup'
import * as inputs from './topics/topic_inline_inputs'
import * as listUpdates from './topics/topic_list_updates'
import * as sources from './topics/selection_sources'
import { handleLastTopicChanged } from './topics/last_topic_broadcast'
import { reconcileLastTopicSnapshot } from './topics/last_topic_snapshot'

// Orchestrates the topic strip of the comments popup. The controller owns the
// topic caches, the selection and its persistence, and the TopicsChannel
// subscription; rendering, drag & drop, REST actions, unread counts, the
// topic-list popup and the self-echo claim bookkeeping live in ./topics/*.
// Methods other controllers, views or tests call stay on the controller,
// most of them as one-line delegations into those modules.
export default class extends Controller {
    static targets = ["list", "creationContainer", "topicListButton"]

    get selectionState() {
        return this._selectionState || (this._selectionState = new TopicSelectionRestoreState())
    }

    get saveOrderState() {
        return this._saveOrderState || (this._saveOrderState = new LastTopicSaveOrderState())
    }

	get lastTopicSave() {
		return this._lastTopicSave || (this._lastTopicSave = new LastTopicSave(this))
	}

    get selfEchoState() {
        return this._selfEchoState || (this._selfEchoState = new LastTopicSelfEchoState())
    }

    // Keep the controller's existing internal surface while the state itself is
    // owned by focused collaborators. Existing lifecycle paths intentionally
    // inspect these values while a request is in flight.
    get _explicitAllMessagesSelection() {
        return this.selectionState.explicitAllMessagesSelection
    }

    set _explicitAllMessagesSelection(value) {
        this.selectionState.explicitAllMessagesSelection = value
    }

    get _pendingPick() {
        return this.selectionState.pendingPick
    }

    set _pendingPick(value) {
        this.selectionState.pendingPick = value
    }

    get _pickCreativeId() {
        return this.selectionState.pickCreativeId
    }

    set _pickCreativeId(value) {
        this.selectionState.pickCreativeId = value
    }

    get _pickTopicId() {
        return this.selectionState.pickTopicId
    }

    set _pickTopicId(value) {
        this.selectionState.pickTopicId = value
    }

    get _saveLastTopicTimer() {
        return this.saveOrderState.timer
    }

    set _saveLastTopicTimer(value) {
        this.saveOrderState.timer = value
    }

    connect() {
        this.reloadTopicSelection = new ReloadTopicSelection(this)
        this.dnd = dragDrop.registerTopicDragDrop(this)
        this.topics = []
        this.canManageTopics = false
        this.canCreateTopic = false
        this.canSetPrimaryAgent = false
        this.subscribedCreativeId = null
        this.topicsSubscription = null
        this._loadTopicsVersion ||= 0
        this._unreadCountsOverlay = null
        this._topicScrollFrame = null
        this._topicScrollInterrupted = false
        this._topicScrollInterruptionVersion ||= 0
        this._explicitAllMessagesSelection ??= false
        // Initial load if creativeId is available (e.g. from dataset if set server-side)
        if (this.creativeId && this.element.dataset.docked !== 'true') {
            this.loadTopics()
            this.subscribe()
        }
        this.handleNewMessage = this.handleNewMessage.bind(this)
        this.handleTopicMoved = this.handleTopicMoved.bind(this)
        this.handleTopicListClose = this.handleTopicListClose.bind(this)
        this.handleTopicScrollInput = this.handleTopicScrollInput.bind(this)
        window.addEventListener('comments--topics:new-message', this.handleNewMessage)
        window.addEventListener('collavre:topic-moved', this.handleTopicMoved)
        this.element.addEventListener('topic-list:close', this.handleTopicListClose)
        this.listTarget.addEventListener('wheel', this.handleTopicScrollInput, { passive: true })
        this.listTarget.addEventListener('touchstart', this.handleTopicScrollInput, { passive: true })
    }

    disconnect() {
        this.dnd?.destroy()
        this.cancelProgrammaticScroll()
        window.removeEventListener('comments--topics:new-message', this.handleNewMessage)
        window.removeEventListener('collavre:topic-moved', this.handleTopicMoved)
        this.element.removeEventListener('topic-list:close', this.handleTopicListClose)
        this.listTarget.removeEventListener('wheel', this.handleTopicScrollInput)
        this.listTarget.removeEventListener('touchstart', this.handleTopicScrollInput)
        this._loadTopicsVersion += 1
        unread.cancelUnreadCountRefresh(this)
        this.unsubscribe()
    }

    onPopupOpened({ creativeId }) {
        this.cancelProgrammaticScroll()
        this._topicScrollInterrupted = false
        this._popupClosed = false
        const previousCreativeId = this.creativeIdValue
        this.creativeIdValue = creativeId
        // Clear stale cached state from the previous creative — otherwise
        // chat-context autofill (command_menu) reads stale values during the
        // window between popup switch and the new topics fetch completing.
        // form_controller's currentTopicId is cleared upstream in
        // popup_controller.notifyChildControllers; here we clear our own
        // mainTopicId (read directly as the autofill fallback) and the cached
        // effective_creative_id. loadTopics() repopulates both.
        delete this.element.dataset.effectiveCreativeId
        this.mainTopicId = null
        // Switching creatives reuses this instance without an onPopupClosed
        // (popup_controller._navigateToEntry calls open()/openForCreative()
        // again), so unread marks from the previous creative would badge the new
        // creative's archived toggle — and never clear, since those ids are not
        // among its topics. Only on an actual switch, though: a docked chat
        // re-opens the *same* creative when a workspace-sync event carries a
        // highlightId (popup_controller.handleCreativeClick), and these marks are
        // transient — loadTopics() cannot rebuild them.
        if (String(previousCreativeId || '') !== String(creativeId || '')) {
            this.archivedWithNewMessages.clear()
            this._explicitAllMessagesSelection = false
            // Scoped to the creative it was archived in; a topic id from another
            // creative must not veto this one's restored selection.
            this.archivedAwayTopicId = null
        }
        // Do not prune retained claims until loadTopics() has resolved this
        // requested creative to its effective stream id. A linked shell and
        // its origin use the same TopicsChannel stream, but only the response
        // tells us that after this cached value has been cleared.
        // Direct history navigation replaces the subscription without firing
        // onPopupClosed(). Keep claims until loadTopics() can resolve whether
        // this requested creative shares the previous effective stream.
        this.subscribe({ preservePendingSelfEchoes: true })
        return this.loadTopics()
    }

    onPopupClosed() {
        this.cancelProgrammaticScroll()
        this._popupClosed = true
        this.selfEchoClaims.releaseAcknowledged()
        this.selfEchoClaims.markPossiblyMissed()
        this._loadTopicsVersion += 1
        unread.cancelUnreadCountRefresh(this)
        // The same creative can reopen before an in-flight save broadcasts.
        // Keep that save's claim so its delayed echo remains recognisable on
        // the replacement subscription; a different creative clears it when
        // it opens.
        this.unsubscribe({ preservePendingSelfEchoes: true })
        this.creativeIdValue = null
        this.topics = []
        this.mainTopicId = null
        this._explicitAllMessagesSelection = false
        this.archivedWithNewMessages.clear()
        this.archivedAwayTopicId = null
        delete this.element.dataset.effectiveCreativeId
    }

    // Archived topics still accept messages, but their chips only exist in the
    // DOM while the archived section is expanded. Remember which ones have
    // unread traffic so the badge can live on the collapsed toggle and survive
    // re-renders. Created lazily: a docked controller can receive popup
    // lifecycle callbacks before connect() has run.
    get archivedWithNewMessages() {
        if (!this._archivedWithNewMessages) this._archivedWithNewMessages = new Set()
        return this._archivedWithNewMessages
    }

    // list_controller asks this before appending a live message to All Messages:
    // CommentsController#index leaves archived-topic comments out of that view,
    // so a stream must not put one there either.
    isArchivedTopic(id) {
        if (!id) return false
        return (this.archivedTopics || []).some(t => String(t.id) === String(id))
    }

    applyArchiveTransition(action, topic) { listUpdates.applyArchiveTransition(this, action, topic) }

    pruneArchivedBadges() { listUpdates.pruneArchivedBadges(this) }

    get creativeId() {
        if (this.creativeIdValue) return this.creativeIdValue

        // Fallback: Check dataset (updated by popup controller)
        if (this.element.dataset.creativeId) return this.element.dataset.creativeId

        // Fallback: URL/DOM checks
        const treeUrl = document.getElementById("creatives")?.dataset?.creativesTreeUrlValue
        if (treeUrl) {
            const urlParams = new URLSearchParams(treeUrl.split('?')[1]);
            return urlParams.get('parent_id') || urlParams.get('id');
        }
        const match = window.location.pathname.match(/\/creatives\/(\d+)/)
        return match ? match[1] : null
    }

    // TopicsChannel and update_last_topic both resolve linked shells through
    // effective_origin. Before a response provides that id, the requested id
    // is the best available stream key. A shell that has already loaded keeps
    // its resolved stream across a close/reopen, so an acknowledgement arriving
    // before the replacement load can still tell that its echo is receivable.
    get effectiveCreativeId() {
        return this.element.dataset.effectiveCreativeId || this.effectiveCreativeIdFor(this.creativeId)
    }

    // A pending pick records the shell rendered in the popup, while channel
    // claims are keyed by the origin stream. Resolve both through the cached
    // mapping before comparing them so a linked-shell replacement keeps a newer
    // pick ahead of an orphaned echo from the previous controller.
    effectiveCreativeIdFor(creativeId) {
        return this.knownEffectiveCreativeIds.get(String(creativeId)) || creativeId
    }

    async loadTopics() {
        if (!this.creativeId) return

        const version = ++this._loadTopicsVersion
        this._unreadCountsOverlay = null
        const selectionEpoch = this.selectionEpoch
        // A response can carry a snapshot produced before a save, while that
        // save's HTTP response reaches us before the snapshot is processed.
        // Remember which local saves had been acknowledged when this load
        // started so their retained claims can still outrank that older view.
        const acknowledgedSaveVersion = this.saveAcknowledgementVersion
        this.activeLoadAcknowledgementVersions.set(version, acknowledgedSaveVersion)
        const creativeId = this.creativeId
        // Clear stale topics from previous creative to prevent name-based
        // dedupe in handleTopicMessage from blocking valid broadcasts
        this.topics = []

        try {
            const response = await fetch(`/creatives/${creativeId}/topics`)
            // Discard stale response if a newer loadTopics() call was made
            if (version !== this._loadTopicsVersion) return

            if (response.status === 404) {
                throw new Error(`Creative ${this.creativeId} not found`)
            }
            if (response.ok) {
                const data = await response.json()
                // A removal or newer load can arrive while a large response is
                // being decoded, after the pre-parse version check above.
                if (version !== this._loadTopicsVersion) return
                const unreadCounts = this._unreadCountsOverlay?.loadVersion === version
                    ? this._unreadCountsOverlay.counts
                    : null
                const topics = unread.applyUnreadCounts(Array.isArray(data) ? data : data.topics, unreadCounts)
                const canManage = Array.isArray(data) ? false : data.can_manage
                const canCreateTopic = Array.isArray(data) ? false : (data.can_create_topic ?? canManage)
                // Assigning an agent is authorized at :write, not :admin, so the
                // release control must follow the same capability — otherwise a
                // write collaborator can pin an agent by drag-and-drop and then
                // has no way to undo it. Falls back to canManage for a server
                // that predates the field.
                const canSetPrimaryAgent = Array.isArray(data) ? false : (data.can_set_primary_agent ?? canManage)
                this.topics = topics
                this.canManageTopics = canManage
                this.canCreateTopic = canCreateTopic
                this.canSetPrimaryAgent = canSetPrimaryAgent
                this.archivedTopics = unread.applyUnreadCounts(data.archived_topics || [], unreadCounts)
                this.pruneArchivedBadges()
                const effectiveCreativeId = data.effective_creative_id
                    ? String(data.effective_creative_id)
                    : String(this.creativeId)
                this.knownEffectiveCreativeIds.set(String(creativeId), effectiveCreativeId)
                const snapshotTopicId = data.last_topic_id ? String(data.last_topic_id) : ""
                const snapshotAllMessages = data.last_topic_all_messages === true
                const snapshotTopicRevision = this.normalizeLastTopicRevision(data.last_topic_revision)
                this.element.dataset.effectiveCreativeId = effectiveCreativeId
                this.remapPendingSelfEchoesForCreative(creativeId, effectiveCreativeId)
                this.releaseAcknowledgedPendingSelfEchoesOutside(effectiveCreativeId)
                const { skipLastTopicReconciliation, keepEmptySelection } = reconcileLastTopicSnapshot(this, {
                    creativeId,
                    effectiveCreativeId,
                    selectionEpoch,
                    acknowledgedSaveVersion,
                    snapshotTopicId,
                    snapshotAllMessages,
                    snapshotTopicRevision,
                })
                // The archive guard only has to outlive the sources that still
                // name the topic. Test the effective selection, not just the
                // preference: an unchanged ?topic_id= outranks it in the getter,
                // so keying on serverLastTopicId would drop the guard while the
                // URL was still pointing at the archived topic. Once nothing
                // names it, a later reselection is honoured normally.
                if (this.archivedAwayTopicId && String(this.currentTopicId) !== this.archivedAwayTopicId) {
                    this.archivedAwayTopicId = null
                }
                this.isInbox = !!data.is_inbox
                this.systemTopicId = data.system_topic_id ? String(data.system_topic_id) : null
                this.mainTopicId = data.main_topic_id ? String(data.main_topic_id) : null
                // Expose effective origin id so chat-context autofill (slash commands)
                // and any other consumer can target the same creative the server uses
                // (linked creatives resolve params[:creative_id] through effective_origin).
                // Migrate localStorage to server if server has no value. An
                // unresolved revisioned save must not turn its retained local
                // selection into another PATCH while reconciliation is deferred.
                if (!skipLastTopicReconciliation) {
                    this.migrateLocalStorage({ keepEmptySelection })
                }

                this.renderTopics(this.topics, this.canManageTopics, this.canCreateTopic, this.canSetPrimaryAgent, creativeId)
                if (this.currentTopicId) this.clearNewMessageBadge(this.currentTopicId)
                if (!skipLastTopicReconciliation) {
                    this.restoreSelection({ keepEmptySelection })
                }
                this.refreshOpenTopicListPopup()
            }
        } catch (e) {
            console.error("Failed to load topics", e)
            throw e
        } finally {
            this.activeLoadAcknowledgementVersions.delete(version)
            this.discardSettledSelfEchoesNoLongerNeeded()
        }
    }

    // keepEmptySelection: the caller established that All Messages is an
    // intentional selection, either from a pick that outran this load or from
    // the explicit All Messages server preference. It names no topic,
    // so it cannot be restored from a topic list and must be reapplied. Without
    // this the Main fallback below treats it as "nothing selected", navigates
    // away from it and persists Main. A prior interim restore may also have
    // dispatched Main, so reapplying sends the authoritative empty selection
    // to downstream controllers again.
    restoreSelection({ keepEmptySelection = this._explicitAllMessagesSelection } = {}) {
        const lastTopicId = this.currentTopicId
        // A deep link controls this popup's view, but it is not a replacement
        // for the saved preference. Replaying the linked selection after a
        // preference broadcast must therefore update the UI without writing the
        // link back over that newer server value.
        const preservePreference = this.hasDeepLinkSelection
        // archiveTopic() switched away from this topic on purpose. The server
        // preference still names it until the debounced save lands, so accept
        // the local intent over the stale server answer for that window.
        if (lastTopicId && String(lastTopicId) !== this.archivedAwayTopicId) {
            // Validate against the topic data, not the rendered DOM. An archived
            // topic is still readable and writable — archiving hides it from the
            // strip, it does not close the conversation. A DOM lookup would bounce
            // the user back to Main every time the archived section is collapsed,
            // because collapsed chips are never rendered. selectTopic expands the
            // section when the selection lands inside it.
            const known = [ ...(this.topics || []), ...(this.archivedTopics || []) ]
            if (known.some(t => String(t.id) === String(lastTopicId))) {
                // Restoring is not a navigation, so it must not undo a collapse
                // the user chose while sitting in this very topic. Only
                // restoreSelection is suppressed; every other selectTopic caller
                // is the user going somewhere, and reveals normally.
                const reveal = this.archivedCollapsedTopicId !== String(lastTopicId)
                this.selectTopic(lastTopicId, { reveal, pick: false, persist: !preservePreference })
                return
            }
        }

        if (keepEmptySelection && !lastTopicId) {
            this.selectTopic("", { pick: false, persist: !preservePreference })
            return
        }

        if (preservePreference && !lastTopicId) {
            this.selectTopic("", { pick: false, persist: false })
            return
        }

        // Not a pick: this fallback is what the current state resolves to, and
        // loadTopics() empties the strip for the length of its fetch, so any
        // re-render landing in that window resolves to Main whatever the user
        // has selected. Counting it as intent would let it outrank the answer
        // it was derived from — and drop the deep link on the way.
        // Before the first topic response there is no Main id yet. The empty
        // placeholder is not an All Messages choice, so it must not be saved as
        // the explicit empty preference introduced for that user action.
        const persistFallback = Boolean(this.mainTopicId) && !preservePreference
        this.selectTopic(this.mainTopicId || "", { pick: false, persist: persistFallback })
    }

    // An archived topic can be opened from the topic strip, the topic-list popup,
    // a deep link, or a restored last-topic. Expand the archived section from this
    // one choke point so the strip always shows which topic is open.
    revealArchivedTopic(id) {
        if (!id || this.showingArchived) return
        if (!this.isArchivedTopic(id)) return

        // Reaching here is a deliberate navigation into the section, so an
        // earlier collapse no longer describes what the user wants.
        this.archivedCollapsedTopicId = null
        this.showingArchived = true
        this.renderTopics(this.topics, this.canManageTopics, this.canCreateTopic, this.canSetPrimaryAgent)
    }

    renderTopics(topics, canManage = false, canCreateTopic = canManage, canSetPrimaryAgent = canManage, sourceCreativeId = this._topicsCreativeId || this.creativeId) {
        const cronMessageDrafts = captureCronMessageDrafts(this.listTarget)
        this.listTarget.innerHTML = topicStripHtml(this, topics, { canManage, canSetPrimaryAgent })
        restoreCronMessageDrafts(this.listTarget, cronMessageDrafts)
        // Which creative the chips now on screen belong to. A click can only
        // ever be about this one, whatever this.creativeId has since become.
        this._renderedCreativeId = sourceCreativeId
        this._topicsCreativeId = sourceCreativeId

        // The create button lives outside the scrolling strip so it stays reachable
        // without horizontal scrolling, no matter how many topics there are.
        inputs.renderCreationContainer(this, canCreateTopic)
    }

    // --- Server actions (./topics/topic_mutation_actions, ./topics/topic_creation_actions)

    saveTopicOrder(topicIds) { return mutations.saveTopicOrder(this, topicIds) }

    deleteTopic(event) { return mutations.deleteTopic(this, event) }

    archiveTopic(event) { return mutations.archiveTopic(this, event) }

    unarchiveTopic(event) { return mutations.unarchiveTopic(this, event) }

    updateTopic(topicId, name) { return mutations.updateTopic(this, topicId, name) }

    createTopic(name) { return creation.createTopic(this, name) }

    createTopicAndMoveComments(commentIds, topicName = null) {
        return creation.createTopicAndMoveComments(this, commentIds, topicName)
    }

    createTopicWithAgent(agent) { return creation.createTopicWithAgent(this, agent) }

    clearTopicPrimaryAgent(event) { return creation.clearTopicPrimaryAgent(this, event) }

    setTopicPrimaryAgent(topicId, agent) { return creation.setTopicPrimaryAgent(this, topicId, agent) }

    // --- Drag & drop (./topics/topic_drag_drop)

    handleTopicReorderDrop(drop) { return dragDrop.handleTopicReorderDrop(this, drop) }

    toggleArchivedTopics(event) {
        event.stopPropagation()
        this.showingArchived = !this.showingArchived
        // Collapsing while the open topic lives in this section is a deliberate
        // choice to hide it, so record it. Every re-render runs restoreSelection
        // → selectTopic → revealArchivedTopic, which would otherwise reopen the
        // section on any unrelated rename, reorder, or topic broadcast.
        this.archivedCollapsedTopicId = !this.showingArchived && this.isArchivedTopic(this.currentTopicId)
            ? String(this.currentTopicId)
            : null
        // No restoreSelection() here: toggling cannot invalidate the selection, and
        // renderTopics already re-applies the active class. Re-selecting would
        // re-expand the section the user just collapsed (selectTopic reveals an
        // archived selection) and pointlessly reload the message list.
        this.renderTopics(this.topics, this.canManageTopics, this.canCreateTopic, this.canSetPrimaryAgent)
    }

    // --- Topic-list popup (./topics/topic_list_popup)

    openTopicListPopup(event) { topicListPopup.openTopicListPopup(this, event) }

    refreshOpenTopicListPopup() { topicListPopup.refreshOpenTopicListPopup(this) }

    get topicListToggleGuard() {
        this._topicListToggleGuard ||= new PopupToggleGuard()
        return this._topicListToggleGuard
    }

    prepareTopicListToggle(event) { topicListPopup.prepareTopicListToggle(this, event) }

    finishTopicListToggle(event) {
        this.topicListToggleGuard.finish(event)
    }

    cancelTopicListToggle(event = {}) {
        this.topicListToggleGuard.cancel(event)
    }

    handleTopicListClose() {
        topicListPopup.setTopicListButtonExpanded(this, false)
    }

    // --- Unread counts (./topics/unread_counts)

    refreshUnreadCounts() { return unread.refreshUnreadCounts(this) }

    handleNewMessage(event) { listUpdates.handleNewMessage(this, event) }

    clearNewMessageBadge(topicId) { listUpdates.clearNewMessageBadge(this, topicId) }

    // --- Inline creation and rename inputs (./topics/topic_inline_inputs)

	openTopicInputFromShortcut(event) {
		if (event.defaultPrevented || event.isComposing || this.creating || !this.hasCreationContainerTarget) return
		if (String(this._renderedCreativeId) !== String(this.creativeId)) return

		const container = this.creationContainerTarget
		if (container.hidden || !container.checkVisibility({ visibilityProperty: true })) return

		const input = container.querySelector('.topic-input')
		if (input) {
			event.preventDefault()
			input.focus()
		} else {
			this.showInput(event)
		}
	}

    showInput(event) { inputs.showInput(this, event) }

    resetInput() { inputs.resetInput(this) }

    handleInputKey(event) { inputs.handleInputKey(this, event) }

    showEditInput(topicEl, topicId) { inputs.showEditInput(this, topicEl, topicId) }

    handleEditKey(event) { inputs.handleEditKey(this, event) }

    cancelEdit(event) { inputs.cancelEdit(this, event) }

    // --- Selection

    select(event) {
        // Ignore if clicking on delete button (though stopPropagation should handle it)
        if (event.target.closest('.delete-topic-btn')) return
        if (event.target.closest('.cron-badge-wrapper')) return
        // Ignore if clicking on edit input
        if (event.target.closest('.topic-edit-input')) return

        // Navigate to source topic when clicking branch icon
        if (event.target.closest('.topic-branch-icon')) {
            const sourceTopicId = event.currentTarget.dataset.sourceTopicId
            if (sourceTopicId) {
                this.selectTopic(sourceTopicId, { userInitiated: true })
                return
            }
        }

        const id = event.currentTarget.dataset.id

        // If clicking on already active topic (not Main), show edit mode
        const selectedTopic = [ ...(this.topics || []), ...(this.archivedTopics || []) ]
            .find(topic => String(topic.id) === String(id))
        if (id && String(this.currentTopicId) === String(id) && this.canManageTopics && !selectedTopic?.read_only) {
            this.showEditInput(event.currentTarget, id)
            return
        }

        this.selectTopic(id, { userInitiated: true })
    }

    selectTopic(id, { reveal = true, pick = true, persist = true, userInitiated = false } = {}) {
        // Only restoreSelection() is guarded, so reaching selectTopic with this
        // id means the user deliberately went back into the archived topic.
        // The transition is over.
        if (this.archivedAwayTopicId && String(id) === this.archivedAwayTopicId) {
            this.archivedAwayTopicId = null
        }
        if (reveal) this.revealArchivedTopic(id)
        this.updateSelectionUI(id, { pick, persist, pending: pick, userInitiated })
        if (userInitiated && pick && persist) this.reloadTopicSelection.remember(id)
        if (id) {
            this.clearNewMessageBadge(id)
        }
        this.dispatch("change", { detail: this.changeDetail(id) })
    }

    changeDetail(id) {
        const topic = [ ...(this.topics || []), ...(this.archivedTopics || []) ]
            .find(candidate => String(candidate.id) === String(id))
        return {
            topicId: id,
            isInbox: this.isInbox,
            systemTopicId: this.systemTopicId,
            mainTopicId: this.mainTopicId,
            readOnly: topic?.read_only || false,
        }
    }

    updateSelectionUI(id, { pick = true, persist = true, pending = false, userInitiated = false } = {}) {
        if (userInitiated) this._topicScrollInterrupted = false
        this.applySelection(id, { pick, persist, pending })
        // Update UI
        let activeEl = null
        this.listTarget.querySelectorAll('.topic-tag').forEach(el => {
            const isActive = String(el.dataset.id) === String(id)
            el.classList.toggle('active', isActive)
            if (isActive) {
                el.classList.remove('has-new-messages')
                activeEl = el
            }
        })
        if (activeEl) this.scrollTopicIntoView(activeEl)
    }

    scrollToActiveTopic() {
        const activeEl = this.listTarget.querySelector('.topic-tag.active')
        if (activeEl) this.scrollTopicIntoView(activeEl)
    }

    scrollTopicIntoView(topic) { scroll.scrollTopicIntoView(this, topic) }

    cancelProgrammaticScroll() { scroll.cancelProgrammaticScroll(this) }

    handleTopicScrollInput() { scroll.interruptProgrammaticScroll(this) }

    handleTopicMoved(event) {
        const { sourceCreativeId, topicId } = event.detail
        // Reload topics if the moved topic belonged to the currently viewed creative
        if (String(sourceCreativeId) === String(this.creativeId)) {
            // If we were viewing the moved topic, switch to Main
            if (String(this.currentTopicId) === String(topicId)) {
                this._topicScrollInterrupted = false
                this.fallbackFromRemovedTopic(topicId)
                this.dispatch("change", { detail: { topicId: "", mainTopicId: this.mainTopicId } })
            }
            this.loadTopics()
        }
    }

    // Priority: overrideTopicId (one-shot, set by deep-link) → URL topic_id → serverLastTopicId.
    // See ./topics/selection_sources.
    get currentTopicId() {
        return sources.currentTopicIdOf(this)
    }

    get hasDeepLinkSelection() {
        return sources.hasDeepLinkSelection(this)
    }

    // Deletion and move tombstones mean "fall back to Main", not that the user
    // picked All Messages. Do not queue a blank preference save while the topic
    // reload is still pending, because the server records blank saves as an
    // explicit All Messages choice.
    fallbackFromRemovedTopic(topicId) {
        this.cancelPendingSaveLastTopic()
        if (String(this._pendingPick?.topicId) === String(topicId)) this._pendingPick = null
        // A link only protects a distinct saved preference behind it. If both
        // sources name the removed topic, releasing the link would otherwise
        // expose that same dead preference and select it again.
        const preservePreference = this.hasDeepLinkSelection &&
            String(this.serverLastTopicId) !== String(topicId)
        sources.releaseDeepLinkSelection(this, topicId)
        if (!preservePreference) {
            this.serverLastTopicId = ""
            this._explicitAllMessagesSelection = false
        }
    }

    setOverrideTopicId(id) {
        this.overrideTopicId = id ? String(id) : ""
    }

    clearOverrideTopicId() {
        this.overrideTopicId = undefined
    }

    set currentTopicId(id) {
        this.applySelection(id)
    }

    // pick: this selection is new intent — the user picked it, or the server
    // told us their preference moved. A restore is not: it re-derives the
    // selection from state already held, so it is never newer than anything and
    // must leave the sources that outrank the preference alone. Recording the
    // preference and saving it happen either way; only the two consequences of
    // *intent* are gated.
    applySelection(id, { pick = true, persist = true, pending = false } = {}) {
        if (persist) this.serverLastTopicId = id ? String(id) : ""
        if (pick) {
            // selectTopic marks picks as pending; a blank direct setter is a
            // programmatic fallback after deletion/archive and should retain
            // the established Main fallback instead of becoming All Messages.
            if (id || pending) this._explicitAllMessagesSelection = !id
            // Writing only the preference leaves the two sources that outrank it
            // in the getter still naming the topic being left, so the getter
            // keeps answering with it: the next renderTopics() lights the old
            // chip and the next restoreSelection() navigates back to it. Both
            // are one-shot pointers at a topic to open, and this selection has
            // moved off it. Dropped only when they disagree — a deep link that
            // resolved to the topic now being selected must keep outranking the
            // stale server last_topic_id for the rest of the popup session.
            sources.releaseSelectionSourcesOtherThan(this, this.serverLastTopicId)
            this.selectionState.recordPick(
                this._renderedCreativeId,
                this.serverLastTopicId,
                { pending }
            )
        }
        if (persist) this.debounceSaveLastTopic(id)
    }

    // Bumped on every selection so an in-flight loadTopics() can tell whether
    // its answer predates a pick the user has since made.
    get selectionEpoch() {
        return this.selectionState.epoch
    }

    set selectionEpoch(value) {
        this.selectionState.epoch = value
    }

    // Did a pick land after the load at `epoch` started, or is there still an
    // unsaved pick about the creative that load describes? A later load can
    // begin before the pick's debounce lands, so request age alone cannot tell
    // whether its answer predates the pick. The strip the click landed on,
    // not by this.creativeId — onPopupOpened assigns that synchronously before
    // the fetch, so a click on the outgoing creative's chips already carries the
    // incoming id. The rendered strip is what the user was actually looking at.
    //
    // An empty pick (All Messages) names no topic to match against the response,
    // and its provenance is the only thing that distinguishes it from a click on
    // a stale strip — so it rests on that test alone. A named pick is checked
    // against the topics too: one whose topic the response does not list was
    // made against a strip that predates a delete, and keeping it would fail the
    // lookup in restoreSelection() and persist Main in its place.
    pickOutranks(epoch, creativeId, topics, archivedTopics) {
        return this.selectionState.outranks(epoch, creativeId, topics, archivedTopics)
    }

    debounceSaveLastTopic(id) {
        this.cancelPendingSaveLastTopic()
        // A linked shell can close before this debounce fires. Closing clears
        // the cached effective origin, and reopening another shell before the
        // callback runs would otherwise claim that shell's raw id even though
        // the save belongs to the stream selected here. Capture the requested
        // creative too: it is the PATCH endpoint, not the effective stream.
        const effectiveCreativeId = this.effectiveCreativeId
        const creativeId = this.creativeId
        this._saveLastTopicTimer = setTimeout(() => {
            this.flushSaveLastTopic(id, effectiveCreativeId, creativeId)
        }, 500)
    }

    // Drop a queued save without sending it. The timer closes over the id it
    // was scheduled with, so a save that is no longer wanted cannot be talked
    // out of its value — only cancelled.
    cancelPendingSaveLastTopic() {
        if (this._saveLastTopicTimer !== undefined && this._saveLastTopicTimer !== null) {
            clearTimeout(this._saveLastTopicTimer)
            this._saveLastTopicTimer = null
        }
    }

    async flushSaveLastTopic(
        id,
        claimedEffectiveCreativeId = this.effectiveCreativeId,
        requestedCreativeId = this.creativeId
    ) {
        this.cancelPendingSaveLastTopic()
        if (!requestedCreativeId) return

        const creativeId = requestedCreativeId
        const effectiveCreativeId = claimedEffectiveCreativeId
        const clientId = this.newLastTopicSaveClientId()
        const pendingPick = this._pendingPick
        // The subscription the echo of this save would arrive on. The claim is
        // taken inside the callback below, which runs whenever the save ahead
        // of it finishes — by then the stream may already be a different one,
        // and a claim taken against a stream we have left is owed a message
        // that cannot arrive.
        const generation = this.subscriptionGenerationFor(effectiveCreativeId)
        // One save at a time. Two PATCHes in flight together are persisted in
        // whatever order the server finishes them, so the preference that
        // sticks need not be the last one picked. Waiting for the one in
        // flight is what makes the order they were picked in the order they
        // are written.
		const context = {
			id, creativeId, effectiveCreativeId, clientId, pendingPick, generation,
		}
		return this.lastTopicSave.enqueue(context)
	}

    newLastTopicSaveClientId() {
        return this.saveOrderState.nextClientId()
    }

    saveLastTopicWithTimeout(creativeId, topicId, clientId) {
        return saveLastTopicWithTimeout(creativeId, topicId, clientId)
    }

    // --- Self-echo claims (./topics/self_echo_claims, ./topics/self_echo_ordering)
    //
    // Ids of saves this client has made and not yet seen come back. The echo of
    // our own save is not news: it names what we already asked for, and by the
    // time it arrives the user may have picked something else — applying it
    // then reverts the newer pick and persists the older topic over it.

    get selfEchoClaims() {
        return this._selfEchoClaims || (this._selfEchoClaims = new SelfEchoClaims(this))
    }

    get selfEchoOrdering() {
        return this._selfEchoOrdering || (this._selfEchoOrdering = new SelfEchoOrdering(this))
    }

    consumeSelfEcho(clientId, lastTopicRevision) { return this.selfEchoClaims.consume(clientId, lastTopicRevision) }

    releasePendingSelfEcho(clientId) { return this.selfEchoClaims.release(clientId) }

    retirePendingSelfEcho(clientId) { return this.selfEchoClaims.retire(clientId) }

    isRetiredSelfEcho(clientId) { return this.selfEchoClaims.isRetired(clientId) }

    acknowledgePendingSelfEcho(clientId) { this.selfEchoClaims.acknowledge(clientId) }

    scheduleAmbiguousPendingSelfEchoRetirement(clientId) { this.selfEchoClaims.scheduleAmbiguousRetirement(clientId) }

    discardSettledSelfEchoesNoLongerNeeded() { this.selfEchoClaims.discardSettledNoLongerNeeded() }

    releaseAcknowledgedPendingSelfEchoesOutside(effectiveCreativeId) {
        this.selfEchoClaims.releaseAcknowledgedOutside(effectiveCreativeId)
    }

    remapPendingSelfEchoesForCreative(requestedCreativeId, effectiveCreativeId) {
        this.selfEchoClaims.remapForCreative(requestedCreativeId, effectiveCreativeId)
    }

    isLastTopicSaveFromThisTab(clientId) { return isLastTopicSaveFromThisTab(clientId) }

    latestPendingSelfEchoTopicIdFor(creativeId, snapshotTopicId, acknowledgedSaveVersion, snapshotTopicRevision) {
        return this.selfEchoOrdering.latestTopicIdFor(creativeId, snapshotTopicId, acknowledgedSaveVersion, snapshotTopicRevision)
    }

    pendingPickWasSupersededWhileClosed(creativeId, snapshotTopicId, snapshotTopicRevision) {
        return this.selfEchoOrdering.pendingPickWasSupersededWhileClosed(creativeId, snapshotTopicId, snapshotTopicRevision)
    }

    hasUnacknowledgedRevisionedSaveFor(creativeId, snapshotTopicRevision) {
        return this.selfEchoOrdering.hasUnacknowledgedRevisionedSaveFor(creativeId, snapshotTopicRevision)
    }

    // State aliases. The claim state is owned by LastTopicSelfEchoState and the
    // save ordering state by LastTopicSaveOrderState; LastTopicSave, the claim
    // modules and the specs read it through these names.
    get pendingSelfEchoes() { return this.selfEchoState.pendingIds }
    get pendingSelfEchoCreativeIds() { return this.selfEchoState.creativeIds }
    get pendingSelfEchoTopicIds() { return this.selfEchoState.topicIds }
    get pendingSelfEchoPreviousTopicIds() { return this.selfEchoState.previousTopicIds }
    get pendingSelfEchoAcknowledgementVersions() { return this.selfEchoState.acknowledgementVersions }
    get pendingSelfEchoRemoteRevisions() { return this.selfEchoState.remoteRevisions }
    // A successful response proves the request committed (see SelfEchoClaims#acknowledge).
    get acknowledgedPendingSelfEchoes() { return this.selfEchoState.acknowledgedIds }
    // Echoes normally remove their claims. A short-lived tombstone retains the
    // save order for GETs already in progress when the echo arrived.
    get settledSelfEchoes() { return this.selfEchoState.settledIds }
    // In flight when the popup unsubscribed (see SelfEchoClaims#markPossiblyMissed).
    get possiblyMissedPendingSelfEchoes() { return this.selfEchoState.possiblyMissedIds }
    // In flight when Action Cable disconnected (see SelfEchoClaims#handleSubscriptionDisconnected).
    get possiblyMissedPendingSelfEchoesDuringDisconnect() { return this.selfEchoState.possiblyMissedDuringDisconnectIds }
    get ambiguousPendingSelfEchoRetirements() { return this.selfEchoState.ambiguousRetirementTimers }
    get retiredSelfEchoSequenceHighWaters() { return this.selfEchoState.retiredSequenceHighWaters }

    // The last preference observed from the server is the baseline for a save.
    // It belongs to an effective creative stream: a controller can move between
    // creatives before the next fetch resolves, and one stream's preference is
    // never evidence about another stream.
    get lastKnownRemoteTopicId() { return this.lastKnownRemoteTopicIdFor(this.effectiveCreativeId) }
    set lastKnownRemoteTopicId(value) { this.setLastKnownRemoteTopicId(this.effectiveCreativeId, value) }
    lastKnownRemoteTopicIdFor(creativeId) { return this.saveOrderState.lastKnownTopicIdFor(creativeId) }
    setLastKnownRemoteTopicId(creativeId, value) { this.saveOrderState.setLastKnownTopicId(creativeId, value) }
    get lastKnownRemoteTopicIds() { return this.saveOrderState.lastKnownRemoteTopicIds }
    // Action Cable is ordered only within a connection. A delayed older message
    // can therefore arrive after a newer GET, response, or broadcast. Keep the
    // server-issued revision per effective stream and never apply it backward.
    observeLastTopicRevision(creativeId, revision) { return this.saveOrderState.observeRevision(creativeId, revision) }
    get highestLastTopicRevisions() { return this.saveOrderState.highestRevisions }
    // The server resolves TopicsChannel subscriptions for linked shells to their
    // origin stream. Keep that result separately from the popup-scoped dataset:
    // the latter is deliberately cleared while a replacement load is pending.
    get knownEffectiveCreativeIds() { return this.saveOrderState.knownEffectiveCreativeIds }
    // The preference row id distinguishes a record recreated after clearing the
    // selection; the per-row revision orders saves made while it exists. Together
    // they are a server-issued ordering token, rather than an inference from a
    // topic id that can repeat in an ABA change (Main -> Alpha -> Main).
    normalizeLastTopicRevision(value) { return this.saveOrderState.normalizeRevision(value) }
    get activeLoadAcknowledgementVersions() { return this.saveOrderState.activeLoadAcknowledgementVersions }
    get saveAcknowledgementVersion() { return this.saveOrderState.acknowledgementVersion }
    set saveAcknowledgementVersion(value) { this.saveOrderState.acknowledgementVersion = value }

    isPersistedAllMessagesSelection(topicId, allMessages) {
        return !topicId && allMessages === true
    }

    get deferredLastTopicReconciliations() {
        return this.saveOrderState.deferredReconciliations
    }

    retryDeferredLastTopicReconciliation(creativeId) {
        const streamCreativeId = String(creativeId)
        if (!this.deferredLastTopicReconciliations.has(streamCreativeId) ||
            String(this.effectiveCreativeId) !== streamCreativeId) return

        this.deferredLastTopicReconciliations.delete(streamCreativeId)
        this.loadTopics()
    }

    // Bumped for an individual stream when that stream is permanently gone. A
    // popup can temporarily subscribe to another creative, so invalidating that
    // subscription must not prevent a queued save for the original stream from
    // claiming its own echo when the user returns to it.
    subscriptionGenerationFor(creativeId) {
        return this.saveOrderState.subscriptionGenerationFor(creativeId)
    }

    get subscriptionGenerations() {
        return this.saveOrderState.subscriptionGenerations
    }

    // The legacy key is adopted only as a stand-in for a preference the server
    // does not hold yet. A winning empty pick or a revisioned cleared preference
    // is an All Messages selection — it just names no topic, so adopting the
    // legacy value would hand the user back a topic they did not ask for and
    // persist it. The caller knows whether the empty value is intentional.
    //
    // The key still goes either way: an intentional empty selection supersedes
    // it, so leaving it behind would only re-apply a value the user moved off.
    migrateLocalStorage({ keepEmptySelection = false } = {}) {
        const key = `collavre_creative_${this.creativeId}_last_topic`
        const localValue = localStorage.getItem(key)
        if (localValue && !this.serverLastTopicId && !keepEmptySelection) {
            this.serverLastTopicId = localValue
            // The migration is a save like any other. Giving it a client id
            // prevents its broadcast from being mistaken for another session's
            // update if the user chooses a topic before that echo arrives.
            this.flushSaveLastTopic(localValue)
        }
        localStorage.removeItem(key)
    }

    subscribe({ preservePendingSelfEchoes = false } = {}) {
        const creativeId = this.creativeId
        if (!creativeId) return

        if (this.topicsSubscription && this.subscribedCreativeId === String(creativeId)) return

        if (this.topicsSubscription) this.unsubscribe({ preservePendingSelfEchoes })

        this.subscribedCreativeId = String(creativeId)
        this.topicsSubscription = createSubscription(
            { channel: 'TopicsChannel', creative_id: this.creativeId },
            {
                received: (data) => this.handleTopicMessage(data),
                disconnected: () => this.selfEchoClaims.handleSubscriptionDisconnected(),
                // A refused subscription is different: it is not retried, so
                // nothing outstanding or queued on this stream can ever settle.
                // Claims for another creative may still settle if the popup returns.
                rejected: () => this.selfEchoClaims.dropForCreative(creativeId),
            }
        )
    }

    unsubscribe({ preservePendingSelfEchoes = false } = {}) {
        if (this.topicsSubscription) {
            this.topicsSubscription.unsubscribe()
            this.topicsSubscription = null
        }
        this.subscribedCreativeId = null
        // The stream is per creative, so echoes still owed to us on the one we
        // are leaving are not coming and nothing can settle their claims.
        // Unlike a dropped connection, there is no reconnect to wait for.
        if (!preservePendingSelfEchoes) this.selfEchoClaims.dropAll()
    }

    handleTopicMessage(data) {
        if (!data) return

        const action = data.action || "created"

	if (action === "cron_changed" || data.cron_changed) {
	    invalidateCreativeTree()
            this.loadTopics()
            return
        }

        if (action === "last_topic_changed") {
            handleLastTopicChanged(this, data)
            return
        }

        if (action === "deleted") {
            this.removeTopic(data.topic_id)
            return
        }

        if (action === "updated" && data.topic) {
            this.updateTopicInList(data.topic)
            return
        }

        if (action === "archived" || action === "unarchived") {
            // loadTopics() only refreshes archivedTopics when its fetch resolves,
            // and list_controller routes every incoming stream through
            // isArchivedTopic in the meantime. The broadcast already carries the
            // membership change, so apply it now rather than letting that window
            // route on the old answer.
            this.applyArchiveTransition(action, data.topic || { id: data.topic_id })
            this.loadTopics()
            return
        }

        if (action === "reordered" && data.topic_ids) {
            this.reorderTopicsFromServer(data.topic_ids)
            return
        }

        if (!data.topic) return

        const topics = this.topics || []
        const existsById = topics.some((topic) => String(topic.id) === String(data.topic.id))
        if (existsById) return
        // Prevent duplicate topic names (e.g. two "Main" topics from race between
        // HTTP loadTopics and WebSocket broadcast)
        const existsByName = data.topic.name && topics.some((topic) => topic.name === data.topic.name)
        if (existsByName) return

        this.topics = [...topics, data.topic]
        // This arrived on the subscription for the creative currently open.
        // Unlike a local re-render of cached topics, it is not about the
        // outgoing creative whose strip may still be on screen during a switch.
        this.renderTopics(
            this.topics,
            this.canManageTopics,
            this.canCreateTopic,
            this.canSetPrimaryAgent,
            this.creativeId
        )

        // Auto-select the new topic if created by the current user
        const currentUserId = document.body.dataset.currentUserId
        if (data.user_id && currentUserId && String(data.user_id) === String(currentUserId)) {
            this.reloadTopicSelection.remember(data.topic.id)
            this.selectTopic(String(data.topic.id))
        } else {
            this.restoreSelection()
        }
    }

    reorderTopicsFromServer(topicIds) { listUpdates.reorderTopicsFromServer(this, topicIds) }

    updateTopicInList(updatedTopic) { listUpdates.updateTopicInList(this, updatedTopic) }

    removeTopic(topicId) { listUpdates.removeTopic(this, topicId) }

    // Localized strings are handed down from the ERB partial as data
    // attributes; the English literals are last-resort fallbacks for when the
    // controller is mounted without them.
    _i18n(key) {
        const translations = {
            set_agent_error: this.element.dataset.topicSetAgentError || 'Unable to assign the agent to this topic.',
            agent_assigned_title: this.element.dataset.topicAgentAssignedTitle || '%{name} is assigned to this topic — click to release',
            clear_agent_confirm: this.element.dataset.topicClearAgentConfirm || 'Release %{name} from this topic? Every agent will be able to respond here again.',
            create_error: this.element.dataset.topicCreateError || 'Unable to create the topic.',
            update_error: this.element.dataset.topicUpdateError || 'Unable to update the topic.',
            delete_error: this.element.dataset.topicDeleteError || 'Unable to delete the topic.',
            archive_error: this.element.dataset.topicArchiveError || 'Unable to archive the topic.',
            restore_error: this.element.dataset.topicRestoreError || 'Unable to restore the topic.'
        }
        return translations[key] || key
    }
}
