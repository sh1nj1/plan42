import { CreativeSaveQueue } from '../creative_save_queue';
import { createEditTickets } from '../background_creative_create';

// The inline row editor's shared state. Every element the editor drives, every
// flag the old setupEditorSession() closure kept in local variables, and the
// session-level actions (bound by bindSessionActions) live on one object, so
// the modules in this directory can share them without import cycles.

// Element ids rendered by _inline_edit_form.html.erb, keyed by the name the
// editor uses for them. A missing element reads as null, as getElementById did.
const ELEMENT_IDS = {
  form: 'inline-edit-form-element',
  descriptionInput: 'inline-creative-description',
  progressInput: 'inline-creative-progress',
  progressValue: 'inline-progress-value',
  upBtn: 'inline-move-up',
  downBtn: 'inline-move-down',
  addBtn: 'inline-add',
  levelDownBtn: 'inline-level-down',
  levelUpBtn: 'inline-level-up',
  deletePopupToggle: 'inline-delete-popup-toggle',
  archiveBtn: 'inline-archive',
  deleteBtn: 'inline-delete',
  deleteWithChildrenBtn: 'inline-delete-with-children',
  linkBtn: 'inline-link',
  unlinkBtn: 'inline-unlink',
  unconvertBtn: 'inline-unconvert',
  closeBtn: 'inline-close',
  methodInput: 'inline-method',
  parentInput: 'inline-parent-id',
  beforeInput: 'inline-before-id',
  afterInput: 'inline-after-id',
  childInput: 'inline-child-id',
  originIdInput: 'inline-origin-id',
  historyAnchorInput: 'inline-history-anchor-id',
  changeGroupTokenInput: 'inline-change-group-token',
  metadataBtn: 'inline-metadata-btn',
  metadataPopup: 'metadata-popup',
  metadataEditor: 'metadata-yaml-editor',
  metadataSaveBtn: 'metadata-save-btn',
  metadataCloseBtn: 'metadata-popup-close',
  // Markdown editor elements
  contentTypeInput: 'inline-content-type',
  markdownEditorInput: 'inline-markdown-editor',
  markdownSourceInput: 'inline-markdown-source',
  markdownWrapper: 'markdown-editor-wrapper',
  markdownTextarea: 'markdown-editor-textarea',
  markdownPreview: 'markdown-preview',
  toggleMarkdownBtn: 'inline-toggle-markdown',
  slideNotice: 'inline-slide-notice',
}

export function queryEditorElements() {
  const elements = {};
  Object.entries(ELEMENT_IDS).forEach(([name, id]) => {
    elements[name] = document.getElementById(id);
  });
  return elements;
}

function initialEditorState() {
  return {
    markdownMode: false,
    // True while the open row is a `.ppt-slide` layout (see slide_lock.js).
    slideLocked: false,
    markdownPreviewTimer: null,
    lexicalEditor: null,
    typeEditor: null,
    currentTree: null,
    currentRowElement: null,
    // Owns the autosave request lifecycle: the debounce timer and the
    // single-flight guard around the in-flight request. `pendingSave` /
    // `isDirty` remain the editor's dirty-tracking flags (what changed), while
    // the queue governs when the request runs. See creative_save_queue.js.
    saveQueue: new CreativeSaveQueue(),
    pendingSave: false,
    uploadsPending: false,
    uploadCompletionPromise: null,
    resolveUploadCompletion: null,
    addNewInProgress: false,
    // hideCurrent() clears currentTree and hides the shared form before its
    // close save settles. Without a separate transition guard, that temporary
    // "no editor" state lets another row or Add reuse the form while the old
    // save still owns its completion and recovery callbacks.
    closeSaveInProgress: false,
    editTickets: createEditTickets(),
    originalContent: '',
    originalProgress: 0,
    originalOriginId: '',
    isDirty: false,
    editorRevision: 0,
    completionCascadePending: false,
    editingPingInterval: null,
    // A render flushes the open row's edits; when that fails and the user keeps
    // them, the row holds later renders too, as long as they stay unsaved.
    keptUnsavedTree: null,
    destroyedCreativeIds: new Set(),
  }
}

// `services` carries what the session borrows from its owner: the listener
// registry torn down on a frame swap and the attachment deleter.
export function createEditorSession(template, services) {
  const elements = queryEditorElements();
  const progressInput = elements.progressInput;
  return {
    template,
    ...services,
    ...elements,
    editorContainer: template.querySelector('[data-lexical-editor-root]'),
    progressCompleteLabel: progressInput?.dataset.completeLabel || 'Complete',
    progressIncompleteLabel: progressInput?.dataset.incompleteLabel || 'Incomplete',
    progressHiddenInput: document.querySelector('input[type="hidden"][name="creative[progress]"]'),
    ...initialEditorState(),
  }
}

// Exposes each `action(session, ...args)` as `session[name](...args)`, which is
// how the modules call one another.
export function bindSessionActions(session, actions) {
  Object.entries(actions).forEach(([name, action]) => {
    session[name] = (...args) => action(session, ...args);
  });
}
