/** @jest-environment jsdom */
import { captureCronMessageDrafts, restoreCronMessageDrafts } from '../cron_message_drafts'

function task(key, { message = 'saved', saved = 'saved', save, del, withInput = true } = {}) {
    const input = withInput
        ? `<input data-cron-badge-target="messageInput" data-cron-saved-message="${saved}" value="${message}">`
        : ''
    return `<div data-cron-key="${key}"${save ? ` data-cron-save-operation="${save}"` : ''}${del ? ` data-cron-delete-operation="${del}"` : ''}>
        ${input}
        <button data-action="click->cron-badge#saveMessage"></button>
        <button data-action="click->cron-badge#destroy"></button>
    </div>`
}

function list(html) {
    const el = document.createElement('div')
    el.innerHTML = html
    return el
}

describe('captureCronMessageDrafts', () => {
    test('captures dirty inputs and in-flight operations only', () => {
        const el = list([
            task('clean'),
            task('no-input', { withInput: false, save: 's0' }),
            task('dirty', { message: 'edited' }),
            task('saving', { save: 's1' }),
            task('deleting', { del: 'd1' }),
        ].join(''))

        const drafts = captureCronMessageDrafts(el)

        expect([...drafts.keys()]).toEqual(['dirty', 'saving', 'deleting'])
        expect(drafts.get('dirty')).toEqual({ message: 'edited', dirty: true, saveOperationId: undefined, deleteOperationId: undefined })
        expect(drafts.get('saving')).toMatchObject({ dirty: false, saveOperationId: 's1' })
        expect(drafts.get('deleting')).toMatchObject({ dirty: false, deleteOperationId: 'd1' })
    })
})

describe('restoreCronMessageDrafts', () => {
    test('re-applies drafts and the disabled state of operations in flight', () => {
        const el = list([
            task('untracked'),
            task('no-input', { withInput: false }),
            task('dirty'),
            task('saving'),
            task('deleting'),
            task('clean-delete'),
        ].join(''))
        const drafts = new Map([
            ['no-input', { message: 'x', dirty: true }],
            ['dirty', { message: 'edited', dirty: true }],
            ['saving', { message: 'pending', dirty: false, saveOperationId: 's1' }],
            ['deleting', { message: 'ignored', dirty: false, deleteOperationId: 'd1' }],
        ])

        restoreCronMessageDrafts(el, drafts)

        const node = key => el.querySelector(`[data-cron-key="${key}"]`)
        expect(node('untracked').querySelector('input').value).toBe('saved')
        expect(node('dirty').querySelector('input').value).toBe('edited')
        expect(node('dirty').querySelector('input').disabled).toBe(false)

        expect(node('saving').querySelector('input').value).toBe('pending')
        expect(node('saving').dataset.cronSaveOperation).toBe('s1')
        expect(node('saving').querySelector('input').disabled).toBe(true)
        expect(node('saving').querySelector('[data-action~="click->cron-badge#saveMessage"]').disabled).toBe(true)

        expect(node('deleting').querySelector('input').value).toBe('saved')
        expect(node('deleting').dataset.cronDeleteOperation).toBe('d1')
        expect(node('deleting').querySelector('[data-action~="click->cron-badge#destroy"]').disabled).toBe(true)
    })
})
