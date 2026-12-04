import csrfFetch from './api/csrf_fetch'
import { alertDialog, confirmDialog } from './utils/dialog'

// After contexts are saved, the server reports agents that the added contexts' workflow rules
// name but that cannot respond on the creative yet. Ask whether to share the creative with them
// (feedback permission). Not awaited by the caller, so the question never holds back later
// context writes. Resolves true when access was granted, false otherwise.
export async function offerContextAgentAccess(element, creativeId, response) {
    const body = await Promise.resolve().then(() => response.json()).catch(() => null)
    const agents = body?.missing_agents || []
    if (!agents.length) return false

    const { contextAgentAccessConfirmText: confirmText = '', contextAgentAccessAddText: addText, contextAgentAccessErrorText: errorText } = element.dataset
    const names = agents.map(agent => agent.name).join(', ')
    if (!await confirmDialog(confirmText.replace('%{names}', names), { confirmText: addText })) return false

    try {
        const granted = await csrfFetch(`/creatives/${creativeId}/grant_context_agents`, {
            method: 'POST',
            headers: { 'Accept': 'application/json', 'Content-Type': 'application/json' },
            body: JSON.stringify({ agent_ids: agents.map(agent => agent.id) })
        })
        if (granted.ok) return true
    } catch (e) {
        console.error('Error granting agent access', e)
    }
    alertDialog(errorText)
    return false
}
