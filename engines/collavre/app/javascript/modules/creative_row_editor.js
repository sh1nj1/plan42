import apiQueue from '../lib/api/queue_manager'
import { createInlineEditor } from './lazy_inline_editor'
import { CreativeTypeEditor } from './creative_type_editor'
import { createListenerRegistry } from './dom_listener_registry'
import { confirmDialog } from '../lib/utils/dialog'
import { createEditorSession, bindSessionActions } from './creative_row_editor/session'
import { stopSessionEditingPing } from './creative_row_editor/editing_presence'
import { bindProgressInput } from './creative_row_editor/progress_input'
import { onLexicalChange, bindMarkdownControls } from './creative_row_editor/markdown_mode'
import { bindSlideNotice } from './creative_row_editor/slide_lock'
import { bindMetadataPopup } from './creative_row_editor/metadata_popup'
import { handleUploadStateChange, uploadControls } from './creative_row_editor/upload_state'
import { updateActionButtonStates } from './creative_row_editor/action_buttons'
import { loadCreative, resetOriginTracking } from './creative_row_editor/creative_data'
import { saveForm } from './creative_row_editor/save_form'
import { requestSave, scheduleSave, captureBufferSnapshot, persistQueuedSave, queueSaveIfDirty } from './creative_row_editor/queued_save'
import { SAVE_FAILED, hideCurrent, closeEditor, beforeNewOrMove } from './creative_row_editor/close_flow'
import { handleEditButtonClick, move } from './creative_row_editor/row_navigation'
import { levelDown, levelUp } from './creative_row_editor/structure_ops'
import { applyDeferredAnchor, addNew, addChild, startNew as startNewRow } from './creative_row_editor/row_creation'
import { bindArchiveButton } from './creative_row_editor/archive_action'
import { bindRemovalActions, bindLinkActions } from './creative_row_editor/removal_actions'
import { handleEditorKeyDown, handleEditorEnterKey } from './creative_row_editor/editor_keys'
import { initializeEventListeners, bindQueueListeners, bindDraftGuards } from './creative_row_editor/session_listeners'

// The inline row editor: one shared form (#inline-edit-form) that moves between
// the rows of the creative tree. This module owns the session lifecycle — it
// builds a session for the mounted template, wires the modules under
// creative_row_editor/ to it, and tears it down on a frame swap. The modules
// share state through the session object (see creative_row_editor/session.js).

let initialized = false;
// The template node the current editor session was built against. Workspace
// frame swaps replace the template without firing turbo:load, so the session
// must be rebuilt whenever a different template node is in the document.
let activeTemplate = null;
let destroyActiveEditor = null;
// Frame-only swaps rebuild the session (see initializeCreativeRowEditor)
// without the outgoing session ever calling hideCurrent()/move(), so the
// editing ping interval it may have started has no other path to stop.
let stopActiveEditingPing = null;
const globalListeners = createListenerRegistry();

function teardownEditorSession() {
  globalListeners.releaseAll();
  if (stopActiveEditingPing) {
    try {
      stopActiveEditingPing();
    } catch (e) {
      console.error('CreativeRowEditor: Failed to stop editing ping', e);
    }
    stopActiveEditingPing = null;
  }
  if (destroyActiveEditor) {
    try {
      destroyActiveEditor();
    } catch (e) {
      console.error('CreativeRowEditor: Failed to destroy inline editor', e);
    }
    destroyActiveEditor = null;
  }
  activeTemplate = null;
}

function deleteAttachment(signedId, { keepalive = false } = {}) {
  if (!signedId) return;
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;
  fetch(`/attachments/${signedId}`, {
    method: 'DELETE',
    headers: {
      'X-CSRF-Token': csrfToken,
    },
    keepalive,
  }).catch(err => console.error('Error deleting attachment:', err));
}

export function initializeCreativeRowEditor() {
  // Rebuild the session on every call: the Stimulus wrapper controller
  // reconnects whenever the workspace center frame swaps its content, which
  // is the only lifecycle signal for non-promoted frame navigations.
  setupEditorSession();
  if (initialized) return;
  initialized = true;

  document.addEventListener('turbo:load', setupEditorSession);
}


// Closing is a later edit request too: a click still waiting on a pending
// create must not reopen the editor after it.
function closeByUser(session, event) {
  return session.editTickets.take() && session.hideCurrent(event);
}

// So is an action confirmed on the open row: the waiting click must not move
// the editor while the dialog is up, or the action would hit the wrong row.
function confirmForCurrent(session, message, options) {
  return session.editTickets.take() && confirmDialog(message, options);
}

const SESSION_ACTIONS = {
  hideCurrent, closeByUser, confirmForCurrent, closeEditor, beforeNewOrMove,
  saveForm, requestSave, scheduleSave, captureBufferSnapshot, persistQueuedSave, queueSaveIfDirty,
  applyDeferredAnchor, updateActionButtonStates, loadCreative, resetOriginTracking,
  handleEditButtonClick, move, addNew, addChild, levelDown, levelUp,
};

function mountInlineEditor(session) {
  if (!session.editorContainer) return;
  try {
    session.lexicalEditor = createInlineEditor(session.editorContainer, {
      onChange: (payload) => onLexicalChange(session, payload),
      onKeyDown: (event, editorInstance) => handleEditorKeyDown(session, event, editorInstance),
      onEnterKey: () => handleEditorEnterKey(session),
      onUploadStateChange: (pending) => handleUploadStateChange(session, pending)
    });
    destroyActiveEditor = () => {
      session.typeEditor.dispose();
      if (session.lexicalEditor && typeof session.lexicalEditor.destroy === 'function') session.lexicalEditor.destroy();
    };
  } catch (e) {
    console.error('CreativeRowEditor: Failed to create inline editor', e);
  }
}

// Initialize queue with current user ID to prevent cross-account data leakage
function startApiQueue() {
  try {
    const currentUserId = document.body.dataset.currentUserId;
    if (apiQueue) {
      apiQueue.initialize(currentUserId);
      apiQueue.start();
    } else {
      console.error('CreativeRowEditor: apiQueue is undefined');
    }
  } catch (e) {
    console.error('CreativeRowEditor: Error initializing apiQueue:', e);
  }
}

function bindToolbar(session) {
  const { closeBtn, upBtn, downBtn, addBtn, levelDownBtn, levelUpBtn } = session;
  bindProgressInput(session);

  closeBtn?.addEventListener('click', session.closeByUser);

  // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
  upBtn.addEventListener('click', () => session.move(-1));
  downBtn.addEventListener('click', () => session.move(1));

  if (addBtn) addBtn.addEventListener('click', session.addNew);
  if (levelDownBtn) levelDownBtn.addEventListener('click', session.levelDown);
  if (levelUpBtn) levelUpBtn.addEventListener('click', session.levelUp);

  bindArchiveButton(session);
  bindRemovalActions(session);
}

// spec: { parentId, container, insertBefore, beforeId?, afterId?, childId? }.
// Missing ids default to '' (as the old positional defaults did).
export function normalizeStartSpec({ parentId, container, insertBefore, beforeId = '', afterId = '', childId = '' }) {
  return { parentId, container, insertBefore, beforeId, afterId, childId };
}

function setupEditorSession() {
  const template = document.getElementById('inline-edit-form');
  if (template && template === activeTemplate) return;
  teardownEditorSession();
  if (!template) return;
  activeTemplate = template;

  const session = createEditorSession(template, { listeners: globalListeners, deleteAttachment });
  bindSessionActions(session, SESSION_ACTIONS);
  session.startNew = (spec) => startNewRow(session, normalizeStartSpec(spec));

  initializeEventListeners(session, session.startNew);
  bindQueueListeners(session);
  mountInlineEditor(session);
  startApiQueue();
  bindDraftGuards(session);
  stopActiveEditingPing = () => stopSessionEditingPing(session);
  session.typeEditor = new CreativeTypeEditor(session.form, () => session.scheduleSave({ immediate: session.typeEditor.value !== undefined }), () => session.saveQueue.saving);

  bindToolbar(session);
  // Exposed for tests and for the document view (creative_tree_row_document_view.js)
  window.creativeRowEditor = {
    ...uploadControls(session),
    // Closes the editor once its draft is on the server; false when the save failed.
    flush: () => session.hideCurrent(undefined, { switching: true, waitForServer: true }).then((result) => result !== SAVE_FAILED)
  };
  bindLinkActions(session);
  bindMetadataPopup(session);
  bindMarkdownControls(session);
  bindSlideNotice(session);
}
