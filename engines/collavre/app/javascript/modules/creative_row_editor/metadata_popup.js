import yaml from 'js-yaml';
import creativesApi from '../../lib/api/creatives';
import { alertDialog } from '../../lib/utils/dialog';

// The YAML metadata popup opened from the inline editor's toolbar.

export function loadMetadataForCreative(session, creativeId) {
  const { metadataPopup, metadataEditor } = session;
  if (!creativeId || !metadataPopup || !metadataEditor) return;
  creativesApi.get(creativeId)
    .then(function (data) {
      const metadataObj = data.data || {};
      const yamlStr = yaml.dump(metadataObj, { lineWidth: -1 });
      metadataEditor.value = yamlStr;
    })
    .catch(function (error) {
      console.error('Failed to load metadata:', error);
      alertDialog('Failed to load metadata');
    });
}

export function isMetadataPopupVisible(session) {
  return session.metadataPopup && session.metadataPopup.style.display !== 'none';
}

// Reload metadata if the popup is open, now for the row the editor opened.
export function reloadOpenMetadata(session, creativeId, data) {
  if (!isMetadataPopupVisible(session)) return;
  session.metadataPopup.dataset.creativeId = creativeId || '';
  if (data.data !== undefined) {
    // Use data already fetched from API response — avoids extra request
    session.metadataEditor.value = yaml.dump(data.data || {}, { lineWidth: -1 });
  } else {
    loadMetadataForCreative(session, creativeId);
  }
}

function toggleMetadataPopup(session) {
  const { metadataPopup } = session;
  const creativeId = session.form.dataset.creativeId;
  if (!creativeId) return;

  if (isMetadataPopupVisible(session)) {
    metadataPopup.style.display = 'none';
    return;
  }

  // A later edit request: a click waiting on a pending create must not
  // move the editor, and the popup saves to the row it was opened on.
  session.editTickets.take();
  metadataPopup.dataset.creativeId = creativeId;
  loadMetadataForCreative(session, creativeId);
  metadataPopup.style.display = 'block';
}

function saveMetadata(session) {
  const { metadataPopup, metadataEditor } = session;
  const creativeId = metadataPopup.dataset.creativeId;
  if (!creativeId) return;

  try {
    // Parse YAML back to JSON
    const yamlStr = metadataEditor.value;
    const parsedData = yaml.load(yamlStr) || {};

    // Send PATCH request
    creativesApi.updateMetadata(creativeId, parsedData)
      .then(function (response) {
        if (response.ok) {
          metadataPopup.style.display = 'none';
        } else {
          return response.json().then(function (data) {
            alertDialog('Failed to save metadata: ' + (data.error || 'Unknown error'));
          });
        }
      })
      .catch(function (error) {
        console.error('Failed to save metadata:', error);
        alertDialog('Failed to save metadata');
      });
  } catch (error) {
    console.error('YAML parse error:', error);
    alertDialog('Invalid YAML format: ' + error.message);
  }
}

// Metadata editor handlers
export function bindMetadataPopup(session) {
  const { metadataBtn, metadataPopup, metadataEditor, metadataCloseBtn, metadataSaveBtn } = session;
  if (!(metadataBtn && metadataPopup && metadataEditor)) return;
  metadataBtn.addEventListener('click', () => toggleMetadataPopup(session));

  if (metadataCloseBtn) {
    metadataCloseBtn.addEventListener('click', function () {
      metadataPopup.style.display = 'none';
    });
  }

  if (metadataSaveBtn) {
    metadataSaveBtn.addEventListener('click', () => saveMetadata(session));
  }
}
