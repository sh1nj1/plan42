// Attachment uploads in flight inside the editor. Saves and closes wait on
// the completion promise, so blob URLs never reach the server.

export function getUploadCompletion(session) {
  if (!session.uploadCompletionPromise) {
    session.uploadCompletionPromise = new Promise(resolve => {
      session.resolveUploadCompletion = resolve;
    });
  }
  return session.uploadCompletionPromise;
}

export function waitForUploads(session) {
  return session.uploadsPending ? getUploadCompletion(session) : Promise.resolve();
}

function settleUploadCompletion(session) {
  session.resolveUploadCompletion();
  session.uploadCompletionPromise = null;
  session.resolveUploadCompletion = null;
}

export function handleUploadStateChange(session, pending) {
  const { closeBtn, template } = session;
  session.uploadsPending = Boolean(pending);
  if (closeBtn) closeBtn.disabled = session.uploadsPending;
  if (template) {
    if (session.uploadsPending) {
      template.dataset.uploading = 'true';
    } else {
      delete template.dataset.uploading;
    }
  }
  if (session.uploadsPending) {
    getUploadCompletion(session);
  } else if (session.resolveUploadCompletion) {
    settleUploadCompletion(session);
  }
  session.updateActionButtonStates();
}

// The upload half of window.creativeRowEditor, used by tests and by the
// document view (creative_tree_row_document_view.js).
export function uploadControls(session) {
  return {
    setUploadsPending: (pending) => {
      if (pending) {
        session.uploadCompletionPromise = new Promise((resolve) => {
          session.resolveUploadCompletion = resolve;
        });
      } else if (session.resolveUploadCompletion) {
        settleUploadCompletion(session);
      }
      handleUploadStateChange(session, pending);
    },
    resolveUploadCompletion: () => {
      if (session.resolveUploadCompletion) {
        session.resolveUploadCompletion();
        session.uploadsPending = false;
        session.uploadCompletionPromise = null;
        session.resolveUploadCompletion = null;
        handleUploadStateChange(session, false);
      }
    },
    isUploadPending: () => session.uploadsPending,
  };
}
