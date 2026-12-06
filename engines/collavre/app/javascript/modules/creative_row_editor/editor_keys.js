// Keyboard shortcuts of the rich editor, and the page-level Enter that adds a
// creative when no editor or control has focus.

// Intercepts Shift+Enter via capture-phase keydown on Lexical's root element.
// Returning true triggers preventDefault + stopImmediatePropagation.
// Shift+Enter → addNew (save & add next)
// Bare Enter → newline (handled by Lexical)
export function handleEditorEnterKey(session) {
  session.addNew();
  return true; // handled — suppress default behavior
}

// Escape closes; Alt+Enter adds a child; Ctrl/Cmd+Shift+. and , change level.
function structureShortcutAction(event) {
  if (event.key === 'Escape') return 'closeByUser';
  if (event.key === 'Enter' && event.altKey) return 'addChild';
  const withModifiers = (event.ctrlKey || event.metaKey) && event.shiftKey;
  if (withModifiers && (event.key === '.' || event.key === '>')) return 'levelDown';
  if (withModifiers && (event.key === ',' || event.key === '<')) return 'levelUp';
  return null;
}

// -1 for ArrowUp / Ctrl+P, 1 for ArrowDown / Ctrl+N, 0 for anything else.
function boundaryDirection(event) {
  const normalizedKey = typeof event.key === 'string' ? event.key.toLowerCase() : '';
  const withControl = event.ctrlKey || event.metaKey;
  if (event.key === 'ArrowUp' || (normalizedKey === 'p' && withControl)) return -1;
  if (event.key === 'ArrowDown' || (normalizedKey === 'n' && withControl)) return 1;
  return 0;
}

export function handleEditorKeyDown(session, event, editorInstance) {
  if (!editorInstance) return;
  const action = structureShortcutAction(event);
  if (action) {
    event.preventDefault();
    session[action]();
    return;
  }
  const direction = boundaryDirection(event);
  if (!direction) return;

  // atStart must reflect the start of the whole document, not just offset 0
  // of the current node — otherwise the start of a second paragraph (e.g.
  // right after pressing Enter) is mistaken for the top and ArrowUp jumps
  // to the row above instead of moving the cursor up. See isSelectionAtDocumentStart.
  const { atStart, atEnd } = session.lexicalEditor.selectionBoundary(editorInstance);
  if (!(direction < 0 ? atStart : atEnd)) return;

  event.preventDefault();
  // Don't call requestSave() here - move() handles async saving via queueSaveIfDirty
  session.move(direction);
  requestAnimationFrame(() => session.lexicalEditor.focus());
}

const INTERACTIVE_SELECTOR = 'input, textarea, select, button, a, [contenteditable="true"], [data-lexical-editor-root]';

function hasModifier(event) {
  return event.altKey || event.ctrlKey || event.metaKey || event.shiftKey;
}

function isInteractiveTarget(target) {
  if (target && target.closest && target.closest(INTERACTIVE_SELECTOR)) return true;
  return Boolean(target && target.isContentEditable);
}

export function handleDocumentEnter(event) {
  if (event.defaultPrevented || event.isComposing) return;
  if (event.key !== 'Enter' || hasModifier(event)) return;
  if (isInteractiveTarget(event.target)) return;
  const addButton = document.querySelector('.creative-actions-row .add-creative-btn, .creative-actions-row .new-root-creative-btn');
  if (!addButton) return;
  event.preventDefault();
  addButton.click();
}
