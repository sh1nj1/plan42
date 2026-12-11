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
  bindAccessToggle(toggle, async requested => {
    const result = await send('/github/account', 'PATCH', { agent_access_enabled: requested });
    if (!result.ok) throw new Error('save failed');
    return Boolean(result.body.agent_access_enabled);
  }, onError);
}

export function bindOwnerDelegation(toggle, send, { creativeId, repository, delegation }, onError) {
  toggle.checked = delegation.get(repository) === true;
  bindAccessToggle(toggle, async enabled => {
    const result = await send(`/github/creatives/${creativeId}/integration/owner_delegation`, 'PATCH', {
      repository,
      enabled,
    });
    if (!result.ok) throw new Error('save failed');
    delegation.set(repository, result.body.enabled);
    return result.body.enabled;
  }, onError);
}

function bindAccessToggle(toggle, save, onError) {
  toggle.addEventListener('change', async () => {
    const requested = toggle.checked;
    toggle.disabled = true;
    try {
      toggle.checked = await save(requested);
    } catch {
      toggle.checked = !requested;
      onError();
    } finally {
      toggle.disabled = false;
    }
  });
}
