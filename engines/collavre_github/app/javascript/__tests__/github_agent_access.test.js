/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals';
import { renderAgentAccess, bindAgentAccess, bindOwnerDelegation } from '../github_agent_access.js';

function elements() {
  const container = document.createElement('label');
  const toggle = document.createElement('input');
  toggle.type = 'checkbox';
  container.appendChild(toggle);
  return { container, toggle };
}

describe('renderAgentAccess', () => {
  test('shows the stored value for a connected user', () => {
    const { container, toggle } = elements();
    renderAgentAccess(container, toggle, { connected: true, account: { agent_access_enabled: true } });
    expect(container.style.display).toBe('flex');
    expect(toggle.checked).toBe(true);
  });

  test('defaults to unchecked when the account has no value', () => {
    const { container, toggle } = elements();
    toggle.checked = true;
    renderAgentAccess(container, toggle, { connected: true, account: {} });
    expect(container.style.display).toBe('flex');
    expect(toggle.checked).toBe(false);
  });

  test('hides the toggle when the user has no account', () => {
    const { container, toggle } = elements();
    renderAgentAccess(container, toggle, { connected: false, account: null });
    expect(container.style.display).toBe('none');
    expect(toggle.checked).toBe(false);
  });

  test('hides the toggle without a status payload', () => {
    const { container, toggle } = elements();
    renderAgentAccess(container, toggle, undefined);
    expect(container.style.display).toBe('none');
  });
});

describe('bindAgentAccess', () => {
  async function change(toggle, checked) {
    toggle.checked = checked;
    toggle.dispatchEvent(new Event('change'));
    await new Promise((resolve) => setTimeout(resolve, 0));
  }

  test('saves the new value and applies the server response', async () => {
    const { toggle } = elements();
    const send = jest.fn().mockResolvedValue({ ok: true, body: { agent_access_enabled: true } });
    const onError = jest.fn();
    bindAgentAccess(toggle, send, onError);

    await change(toggle, true);

    expect(send).toHaveBeenCalledWith('/github/account', 'PATCH', { agent_access_enabled: true });
    expect(toggle.checked).toBe(true);
    expect(toggle.disabled).toBe(false);
    expect(onError).not.toHaveBeenCalled();
  });

  test('restores the previous value when the server refuses', async () => {
    const { toggle } = elements();
    const send = jest.fn().mockResolvedValue({ ok: false, body: { error: 'not_connected' } });
    const onError = jest.fn();
    bindAgentAccess(toggle, send, onError);

    await change(toggle, true);

    expect(toggle.checked).toBe(false);
    expect(toggle.disabled).toBe(false);
    expect(onError).toHaveBeenCalledTimes(1);
  });

  test('restores the previous value when the request fails', async () => {
    const { toggle } = elements();
    toggle.checked = true;
    const send = jest.fn().mockRejectedValue(new Error('network'));
    const onError = jest.fn();
    bindAgentAccess(toggle, send, onError);

    await change(toggle, false);

    expect(send).toHaveBeenCalledWith('/github/account', 'PATCH', { agent_access_enabled: false });
    expect(toggle.checked).toBe(true);
    expect(onError).toHaveBeenCalledTimes(1);
  });
});

describe('bindOwnerDelegation', () => {
  test('defaults to off and saves consent for the selected repository', async () => {
    const { toggle } = elements();
    const delegation = new Map();
    const send = jest.fn().mockResolvedValue({ ok: true, body: { enabled: true } });
    const onError = jest.fn();
    bindOwnerDelegation(toggle, send, { creativeId: 7, repository: 'acme/app', delegation }, onError);

    expect(toggle.checked).toBe(false);
    toggle.checked = true;
    toggle.dispatchEvent(new Event('change'));
    await new Promise(resolve => setTimeout(resolve, 0));

    expect(send).toHaveBeenCalledWith('/github/creatives/7/integration/owner_delegation', 'PATCH', {
      repository: 'acme/app', enabled: true,
    });
    expect(delegation.get('acme/app')).toBe(true);
    expect(toggle.checked).toBe(true);
    expect(onError).not.toHaveBeenCalled();
  });

  test('restores stored consent if revocation fails', async () => {
    const { toggle } = elements();
    const delegation = new Map([['acme/app', true]]);
    const send = jest.fn().mockResolvedValue({ ok: false });
    const onError = jest.fn();
    bindOwnerDelegation(toggle, send, { creativeId: 7, repository: 'acme/app', delegation }, onError);

    expect(toggle.checked).toBe(true);
    toggle.checked = false;
    toggle.dispatchEvent(new Event('change'));
    await new Promise(resolve => setTimeout(resolve, 0));

    expect(toggle.checked).toBe(true);
    expect(delegation.get('acme/app')).toBe(true);
    expect(onError).toHaveBeenCalledTimes(1);
  });
});
