/**
 * "Allow AI agents to use my GitHub account" toggle in the integration modal.
 * The setting belongs to the user's GitHub account (not the creative), so it
 * is shown whenever the current user has connected an account.
 */

/** Show the toggle for a connected user and reflect the stored value. */
export function renderAgentAccess(container, toggle, status) {
  const account = status && status.connected ? status.account : null;
  container.style.display = account ? 'flex' : 'none';
  toggle.checked = Boolean(account && account.agent_access_enabled);
}

/**
 * Save the toggle on change. `send` is `sendJson`-shaped:
 * (url, method, payload) => Promise<{ ok, body }>. A failed save restores the
 * previous value and reports through `onError`.
 */
export function bindAgentAccess(toggle, send, onError) {
  toggle.addEventListener('change', function () {
    const requested = toggle.checked;
    toggle.disabled = true;
    return send('/github/account', 'PATCH', { agent_access_enabled: requested })
      .then(function (result) {
        if (!result.ok) throw new Error('save failed');
        toggle.checked = Boolean(result.body.agent_access_enabled);
      })
      .catch(function () {
        toggle.checked = !requested;
        onError();
      })
      .finally(function () {
        toggle.disabled = false;
      });
  });
}
