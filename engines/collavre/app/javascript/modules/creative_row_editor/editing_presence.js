// Editing presence: the `creative-editing:start` / `creative-editing:stop`
// events the sync controller and the tree controller listen to, the ping that
// keeps the edit lock alive, and the toolbar's save-status label.

export function announceEditingStop(creativeId) {
  document.dispatchEvent(new CustomEvent('creative-editing:stop', {
    detail: { creativeId }
  }));
}

export function stopEditingPing(session) {
  if (session.editingPingInterval) {
    clearInterval(session.editingPingInterval);
    session.editingPingInterval = null;
  }
}

// Announces that a creative is being edited and keeps re-announcing it: the
// sync controller expires the lock when the pings stop, so a single event
// is not enough. Every path that puts the editor on a persisted row must go
// through this.
export function startEditingPresence(session, creativeId) {
  const parsedId = parseInt(creativeId, 10);
  if (Number.isNaN(parsedId)) return;
  const announce = () => document.dispatchEvent(new CustomEvent('creative-editing:start', {
    detail: { creativeId: parsedId }
  }));
  announce();
  stopEditingPing(session);
  session.editingPingInterval = setInterval(announce, 3000);
}

// Registered with the module-level teardown so a workspace frame swap —
// which rebuilds the session without ever calling hideCurrent()/move() on
// the outgoing one — still stops this session's ping and reports the
// creative it was pinging for as no longer being edited.
export function stopSessionEditingPing(session) {
  if (!session.editingPingInterval) return;
  const editCreativeId = session.form.dataset.creativeId;
  stopEditingPing(session);
  if (editCreativeId) announceEditingStop(parseInt(editCreativeId, 10));
}

// Reflect the inline editor's save lifecycle in the toolbar row.
// Plain JS controller can't call the i18n `t()` helper, so the localized
// strings are carried on the span's data-* attributes (set in the ERB).
// state: 'pending' | 'saving' | 'saved' | 'error' | '' (cleared).
// 'pending' = dirty, waiting out the debounce; 'saving' = request in flight.
export function setSaveStatus(state) {
  const el = document.getElementById('inline-save-status');
  if (!el) return;
  const label = state ? el.dataset[`label${state.charAt(0).toUpperCase()}${state.slice(1)}`] : '';
  el.textContent = label || '';
  el.dataset.state = state || '';
}
