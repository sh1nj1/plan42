/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

const alertDialog = jest.fn(() => Promise.resolve())
const confirmDialog = jest.fn()
jest.unstable_mockModule('../utils/dialog', () => ({ alertDialog, confirmDialog }))

const { offerContextAgentAccess } = await import('../context_agent_access')

const AGENTS = [{ id: 7, name: 'Kollavy' }, { id: 8, name: 'Reviewer' }]
const response = (body, ok = true) => ({ ok, headers: new Headers(), json: () => Promise.resolve(body) })

describe('offerContextAgentAccess', () => {
    let element

    beforeEach(() => {
        alertDialog.mockClear()
        confirmDialog.mockReset()
        document.head.innerHTML = '<meta name="csrf-token" content="token">'
        document.body.innerHTML = `<div data-context-agent-access-confirm-text="Add %{names}?"
             data-context-agent-access-add-text="Add" data-context-agent-access-error-text="Could not add"></div>`
        element = document.body.firstElementChild
        global.fetch = jest.fn(() => Promise.resolve(response({ granted_ids: [7, 8] })))
    })

    test('asks to add the reported agents and grants them on confirm', async () => {
        confirmDialog.mockResolvedValue(true)

        await expect(offerContextAgentAccess(element, '42', response({ missing_agents: AGENTS }))).resolves.toBe(true)

        expect(confirmDialog).toHaveBeenCalledWith('Add Kollavy, Reviewer?', { confirmText: 'Add' })
        const [url, options] = global.fetch.mock.calls[0]
        expect(url).toBe('/creatives/42/grant_context_agents')
        expect(options.method).toBe('POST')
        expect(options.headers.get('X-CSRF-Token')).toBe('token')
        expect(JSON.parse(options.body)).toEqual({ agent_ids: [7, 8] })
        expect(alertDialog).not.toHaveBeenCalled()
    })

    test('does not grant when the user declines', async () => {
        confirmDialog.mockResolvedValue(false)

        await expect(offerContextAgentAccess(element, '42', response({ missing_agents: AGENTS }))).resolves.toBe(false)

        expect(global.fetch).not.toHaveBeenCalled()
    })

    test('does not ask when no agent is missing or the body is not JSON', async () => {
        await expect(offerContextAgentAccess(element, '42', response({ missing_agents: [] }))).resolves.toBe(false)
        await expect(offerContextAgentAccess(element, '42', response(null))).resolves.toBe(false)
        await expect(offerContextAgentAccess(element, '42', {})).resolves.toBe(false)

        expect(confirmDialog).not.toHaveBeenCalled()
    })

    test('alerts when granting fails or errors', async () => {
        confirmDialog.mockResolvedValue(true)
        jest.spyOn(console, 'error').mockImplementation(() => {})
        global.fetch = jest.fn()
            .mockResolvedValueOnce(response({ error: 'no' }, false))
            .mockRejectedValueOnce(new Error('offline'))

        await expect(offerContextAgentAccess(element, '42', response({ missing_agents: AGENTS }))).resolves.toBe(false)
        await expect(offerContextAgentAccess(element, '42', response({ missing_agents: AGENTS }))).resolves.toBe(false)

        expect(alertDialog).toHaveBeenCalledTimes(2)
        expect(alertDialog).toHaveBeenCalledWith('Could not add')
        console.error.mockRestore()
    })

    test('uses an empty message when the confirm text is missing', async () => {
        delete element.dataset.contextAgentAccessConfirmText
        confirmDialog.mockResolvedValue(false)

        await offerContextAgentAccess(element, '42', response({ missing_agents: AGENTS }))

        expect(confirmDialog).toHaveBeenCalledWith('', { confirmText: 'Add' })
    })
})
