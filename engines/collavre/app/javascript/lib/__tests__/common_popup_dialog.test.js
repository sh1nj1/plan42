/**
 * @jest-environment jsdom
 */
import CommonPopup from '../common_popup'
import { confirmDialog } from '../utils/dialog'
import { isDialogOpen } from '../utils/dialog_state'

// A confirm raised from inside a popup is appended to <body>, outside the
// popup element. Answering it must not count as clicking away from the popup.
describe('CommonPopup outside click while a dialog is open', () => {
    let popup

    beforeEach(() => {
        const element = document.createElement('div')
        element.appendChild(document.createElement('ul'))
        document.body.appendChild(element)
        popup = new CommonPopup(element)
        element.style.display = 'block'
        document.addEventListener('mousedown', popup.handleOutsideClick)
    })

    afterEach(() => {
        document.removeEventListener('mousedown', popup.handleOutsideClick)
        document.body.innerHTML = ''
    })

    const press = (target) => target.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))
    const dialogButton = (kind) => document.querySelector(`dialog .modal-dialog-btn-${kind}`)

    test.each([
        ['cancelling', 'secondary', false],
        ['confirming', 'danger', true]
    ])('%s the dialog keeps the popup open', async (_label, kind, expected) => {
        const answer = confirmDialog('Remove?', { danger: true })
        expect(isDialogOpen()).toBe(true)

        const button = dialogButton(kind)
        press(button)
        expect(popup.isOpen()).toBe(true)

        button.click()
        await expect(answer).resolves.toBe(expected)
        expect(isDialogOpen()).toBe(false)
        expect(popup.isOpen()).toBe(true)
    })

    test('an outside click still closes the popup once the dialog is gone', async () => {
        const answer = confirmDialog('Remove?')
        dialogButton('secondary').click()
        await answer

        press(document.body)
        expect(popup.isOpen()).toBe(false)
    })
})
