import { isProgressComplete, progressValueChangedFrom } from '../creative_progress';
import { treeRowElement } from '../creative_row_editor_helpers';
import { alertDialog } from '../../lib/utils/dialog';

// The inline editor's completion checkbox and the hidden progress field that
// is submitted in its place while the checkbox is disabled.

export function formatProgressDisplay(session, value) {
  return isProgressComplete(value) ? session.progressCompleteLabel : session.progressIncompleteLabel;
}

export function readProgressValue(session) {
  if (!session.progressInput) return 0;
  return session.progressInput.checked ? 1 : 0;
}

export function progressValueChanged(session) {
  if (!session.progressInput) return false;
  return progressValueChangedFrom(session.originalProgress, session.progressInput.checked);
}

export function setProgressState(session, value) {
  const { progressInput, progressValue } = session;
  if (!progressInput) return;
  const complete = isProgressComplete(value);
  progressInput.checked = complete;
  if (progressValue) {
    progressValue.textContent = formatProgressDisplay(session, value);
  }
}

export function updateProgressInputAvailability(session, value) {
  const { progressInput, progressHiddenInput } = session;
  if (!progressInput) return;
  const hasChildren = currentRowHasChildren(session);
  const complete = isProgressComplete(value);
  const shouldDisable = hasChildren && complete;
  progressInput.disabled = shouldDisable;
  if (progressHiddenInput) {
    progressHiddenInput.disabled = false;
    progressHiddenInput.value = shouldDisable ? '1' : '0';
  }
}

// The server's answer, carried on the row by TreeBuilder's `has_children`. It is
// set whether or not the children have been fetched, so it is the only reliable
// source for a collapsed node — its children container is rendered empty with
// `data-loaded="false"` until the user expands it.
export function rowFlagHasChildren(row) {
  return !!(row && (row.hasChildren || row.getAttribute?.('has-children')));
}

export function currentRowHasChildren(session) {
  return rowFlagHasChildren(session.currentRowElement || (session.currentTree ? treeRowElement(session.currentTree) : null));
}

function handleProgressChange(session) {
  const { progressInput, progressValue } = session;
  session.editorRevision += 1;
  if (progressValue) {
    progressValue.textContent = formatProgressDisplay(session, readProgressValue(session));
  }
  session.completionCascadePending = false;
  const hasChildren = currentRowHasChildren(session);
  const shouldCascade = hasChildren && progressValueChanged(session);
  if (shouldCascade) {
    session.completionCascadePending = true;
    const alertMessage = progressInput.dataset.childrenAlertMessage;
    if (alertMessage) {
      alertDialog(alertMessage);
    }
  }
  updateProgressInputAvailability(session, readProgressValue(session));
  // Save immediately on checkbox change to prevent losing the last toggle
  // when the user navigates away before the debounce timer fires.
  session.pendingSave = true;
  session.saveQueue.cancelTimer();
  session.requestSave();
}

export function bindProgressInput(session) {
  if (session.progressInput) {
    session.progressInput.addEventListener('change', () => handleProgressChange(session));
  }
}

// A save that does not persist progress must not submit it either: both
// progress fields are disabled for the request and restored afterwards.
// Returns the restore callback.
export function suspendProgressInputs(session, shouldPersistProgress) {
  const { progressInput, progressHiddenInput } = session;
  const progressInputsDisabled = progressInput?.disabled ?? false;
  const hiddenProgressDisabled = progressHiddenInput?.disabled ?? false;

  if (!shouldPersistProgress) {
    if (progressInput) progressInput.disabled = true;
    if (progressHiddenInput) progressHiddenInput.disabled = true;
  }
  return function () {
    if (!shouldPersistProgress) {
      if (progressInput) progressInput.disabled = progressInputsDisabled;
      if (progressHiddenInput) progressHiddenInput.disabled = hiddenProgressDisabled;
    }
  };
}
