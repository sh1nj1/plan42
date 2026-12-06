/** @jest-environment jsdom */
import {
    ICON_ARCHIVE,
    ICON_RESTORE,
    escapeAttr,
    agentAvatarHtml,
    topicChipButtonsHtml,
    topicChipHtml,
    archivedTopicChipHtml,
    archivedSectionHtml,
    allMessagesLabel,
    topicStripHtml,
    addTopicButtonHtml,
    newTopicInputHtml,
    topicEditInputHtml,
    topicListModalHtml,
} from '../topic_chip_html'

function fakeController(overrides = {}) {
    const element = document.createElement('div')
    return {
        element,
        listTarget: document.createElement('div'),
        currentTopicId: '',
        mainTopicId: null,
        systemTopicId: null,
        archivedTopics: [],
        archivedWithNewMessages: new Set(),
        showingArchived: false,
        _i18n: key => (key === 'agent_assigned_title' ? 'Assigned %{name}' : key),
        ...overrides,
    }
}

function fragment(html) {
    const container = document.createElement('div')
    container.innerHTML = html
    return container
}

describe('escapeAttr', () => {
    test('returns an empty string for blank input', () => {
        expect(escapeAttr('')).toBe('')
        expect(escapeAttr(null)).toBe('')
        expect(escapeAttr(undefined)).toBe('')
    })

    test('escapes every attribute-significant character', () => {
        expect(escapeAttr(`a&b"c'd<e>f`)).toBe('a&amp;b&quot;c&#39;d&lt;e&gt;f')
    })
})

describe('agentAvatarHtml', () => {
    const agent = { name: 'Bot "Q"', avatar_url: '/a.png?x=1&y=2', initial: 'B' }

    test('renders a plain badge without a topic id', () => {
        const root = fragment(agentAvatarHtml(fakeController(), agent)).firstElementChild
        expect(root.classList.contains('topic-agent-avatar-releasable')).toBe(false)
        expect(root.hasAttribute('data-action')).toBe(false)
        expect(root.getAttribute('title')).toBe('Bot "Q"')
        expect(root.querySelector('img').getAttribute('src')).toBe('/a.png?x=1&y=2')
        expect(root.querySelector('.avatar-initial')).toBeNull()
    })

    test('treats an undefined topic id as a plain badge', () => {
        const root = fragment(agentAvatarHtml(fakeController(), agent, undefined)).firstElementChild
        expect(root.hasAttribute('data-action')).toBe(false)
    })

    test('renders the release control with a localized title and initial', () => {
        const html = agentAvatarHtml(fakeController(), { ...agent, default_avatar: true }, 7)
        const root = fragment(html).firstElementChild
        expect(root.classList.contains('topic-agent-avatar-releasable')).toBe(true)
        expect(root.dataset.action).toBe('click->comments--topics#clearTopicPrimaryAgent')
        expect(root.dataset.id).toBe('7')
        expect(root.getAttribute('role')).toBe('button')
        expect(root.getAttribute('title')).toBe('Assigned Bot "Q"')
        expect(root.querySelector('.avatar-initial').textContent).toBe('B')
    })
})

describe('topicChipButtonsHtml', () => {
    test('renders nothing without manage permission or for read-only topics', () => {
        expect(topicChipButtonsHtml(fakeController(), { id: 1 }, false)).toBe('')
        expect(topicChipButtonsHtml(fakeController(), { id: 1, read_only: true }, true)).toBe('')
    })

    test('offers archive and delete for ordinary topics', () => {
        const root = fragment(topicChipButtonsHtml(fakeController({ mainTopicId: '9' }), { id: 1 }, true))
        expect(root.querySelector('.archive-topic-btn').dataset.id).toBe('1')
        expect(root.querySelector('.archive-topic-btn svg')).not.toBeNull()
        expect(ICON_ARCHIVE).toContain('<svg')
        expect(root.querySelector('.delete-topic-btn').dataset.id).toBe('1')
    })

    test('never offers archive for Main', () => {
        const root = fragment(topicChipButtonsHtml(fakeController({ mainTopicId: '1' }), { id: 1 }, true))
        expect(root.querySelector('.archive-topic-btn')).toBeNull()
        expect(root.querySelector('.delete-topic-btn')).not.toBeNull()
    })
})

describe('topicChipHtml', () => {
    test('renders an inactive chip with display name, branch link and badges', () => {
        const topic = {
            id: 3, name: 'raw', display_name: 'Shown', source_topic_id: 2,
            cron_badge_html: '<i class="cron"></i><style>.topic-tag { display: none }</style>', unread_count: 4,
        }
        const chip = fragment(topicChipHtml(fakeController(), topic, { canManage: false, canSetPrimaryAgent: false }))
            .firstElementChild
        expect(chip.classList.contains('active')).toBe(false)
        expect(chip.getAttribute('draggable')).toBe('true')
        expect(chip.dataset.topicReorderable).toBe('false')
        expect(chip.dataset.id).toBe('3')
        expect(chip.dataset.sourceTopicId).toBe('2')
        expect(chip.dataset.dndReadOnly).toBe('false')
        expect(chip.querySelector('.topic-branch-icon')).not.toBeNull()
        expect(chip.querySelector('.cron')).not.toBeNull()
        expect(chip.querySelector('style')).toBeNull()
        expect(chip.querySelector('.topic-unread-badge').textContent).toBe('4')
        expect(chip.textContent).toContain('#Shown')
        expect(chip.querySelector('button')).toBeNull()
    })

    test('renders an active, draggable chip with a releasable agent avatar', () => {
        const topic = { id: 5, name: 'Named', primary_agent: { name: 'A', avatar_url: '/a' } }
        const controller = fakeController({ currentTopicId: '5' })
        const chip = fragment(topicChipHtml(controller, topic, { canManage: true, canSetPrimaryAgent: true }))
            .firstElementChild
        expect(chip.classList.contains('active')).toBe(true)
        expect(chip.getAttribute('draggable')).toBe('true')
        expect(chip.dataset.topicReorderable).toBe('true')
        expect(chip.hasAttribute('data-source-topic-id')).toBe(false)
        expect(chip.querySelector('.topic-agent-avatar-releasable').dataset.id).toBe('5')
        expect(chip.textContent).toContain('#Named')
        expect(chip.querySelector('.delete-topic-btn')).not.toBeNull()
    })

    test('does not offer to release a session-locked agent or reorder a read-only topic', () => {
        const topic = { id: 6, name: 'Session', read_only: true, agent_locked: true, primary_agent: { name: 'A', avatar_url: '/a' } }
        const chip = fragment(topicChipHtml(fakeController(), topic, { canManage: true, canSetPrimaryAgent: true }))
            .firstElementChild
        expect(chip.getAttribute('draggable')).toBe('true')
        expect(chip.dataset.topicReorderable).toBe('false')
        expect(chip.dataset.dndReadOnly).toBe('true')
        expect(chip.querySelector('.topic-agent-avatar-wrapper')).not.toBeNull()
        expect(chip.querySelector('.topic-agent-avatar-releasable')).toBeNull()
    })
})

describe('archived section', () => {
    test('archivedTopicChipHtml marks the active chip and unread archived topics', () => {
        const controller = fakeController({ currentTopicId: '8', archivedWithNewMessages: new Set(['8']) })
        const chip = fragment(archivedTopicChipHtml(controller, { id: 8, name: 'Old', cron_badge_html: '<b class="c"></b>', unread_count: 1 }, true))
            .firstElementChild
        expect(chip.className).toBe('topic-tag topic-archived active has-new-messages')
        expect(chip.querySelector('.c')).not.toBeNull()
        expect(chip.querySelector('.unarchive-topic-btn svg')).not.toBeNull()
        expect(ICON_RESTORE).toContain('<svg')
    })

    test('archivedTopicChipHtml renders a plain chip otherwise', () => {
        const chip = fragment(archivedTopicChipHtml(fakeController(), { id: 8, name: 'Old' }, false)).firstElementChild
        expect(chip.className).toBe('topic-tag topic-archived')
        expect(chip.querySelector('button')).toBeNull()
    })

    test('archivedSectionHtml renders nothing without archived topics', () => {
        expect(archivedSectionHtml(fakeController({ archivedTopics: null }), true)).toBe('')
        expect(archivedSectionHtml(fakeController({ archivedTopics: [] }), true)).toBe('')
    })

    test('archivedSectionHtml renders a collapsed toggle with the count', () => {
        const root = fragment(archivedSectionHtml(fakeController({ archivedTopics: [{ id: 1, name: 'A' }] }), true))
        const toggle = root.querySelector('.topic-archived-toggle')
        expect(toggle.classList.contains('has-new-messages')).toBe(false)
        expect(toggle.textContent.trim()).toBe('1')
        expect(root.querySelector('.topic-archived')).toBeNull()
    })

    test('archivedSectionHtml expands chips and badges the toggle', () => {
        const controller = fakeController({
            archivedTopics: [{ id: 1, name: 'A' }, { id: 2, name: 'B' }],
            archivedWithNewMessages: new Set(['2']),
            showingArchived: true,
        })
        const root = fragment(archivedSectionHtml(controller, false))
        expect(root.querySelector('.topic-archived-toggle').classList.contains('has-new-messages')).toBe(true)
        expect([...root.querySelectorAll('.topic-archived')].map(el => el.dataset.id)).toEqual(['1', '2'])
    })
})

describe('topicStripHtml', () => {
    test('puts Main first, then other topics, then All Messages and the archive', () => {
        const controller = fakeController({ mainTopicId: '2', archivedTopics: [{ id: 9, name: 'Z' }] })
        controller.element.dataset.topicMainText = 'Everything'
        const root = fragment(topicStripHtml(controller, [{ id: 1, name: 'One' }, { id: 2, name: 'Main' }], { canManage: false }))
        expect([...root.querySelectorAll('.topic-tag')].map(el => el.dataset.id)).toEqual(['2', '1', ''])
        const all = root.querySelector('.topic-all-messages')
        expect(all.classList.contains('active')).toBe(true)
        expect(all.textContent).toBe('📋 Everything')
        expect(root.querySelector('.topic-archived-toggle')).not.toBeNull()
    })

    test('keeps every topic when Main is unknown or not listed', () => {
        const unknown = fragment(topicStripHtml(fakeController({ currentTopicId: '1' }), [{ id: 1, name: 'One' }], {}))
        expect(unknown.querySelector('.topic-all-messages').classList.contains('active')).toBe(false)
        expect(unknown.querySelectorAll('.topic-tag').length).toBe(2)
        expect(unknown.textContent).toContain('All Messages')

        const unlisted = fragment(topicStripHtml(fakeController({ mainTopicId: '7' }), [{ id: 1, name: 'One' }], {}))
        expect([...unlisted.querySelectorAll('.topic-tag')].map(el => el.dataset.id)).toEqual(['1', ''])
    })

    test('allMessagesLabel falls back to English', () => {
        expect(allMessagesLabel(fakeController())).toBe('All Messages')
    })
})

describe('input and popup markup', () => {
    test('addTopicButtonHtml renders the + button', () => {
        expect(fragment(addTopicButtonHtml()).querySelector('.add-topic-btn').dataset.action)
            .toBe('click->comments--topics#showInput')
    })

    test('newTopicInputHtml wires the creation input', () => {
        const input = fragment(newTopicInputHtml('Name it')).querySelector('input')
        expect(input.placeholder).toBe('Name it')
        expect(input.dataset.action).toBe('keydown->comments--topics#handleInputKey blur->comments--topics#resetInput')
    })

    test('topicEditInputHtml wires the rename input', () => {
        const name = `Old "' & <new>`
        const input = fragment(topicEditInputHtml(name, 4)).querySelector('input')
        expect(input.value).toBe(name)
        expect(input.dataset.action).toBe('keydown->comments--topics#handleEditKey blur->comments--topics#cancelEdit')
        expect(input.dataset.topicId).toBe('4')
        expect(input.classList.contains('topic-edit-input')).toBe(true)
    })

    test('topicListModalHtml renders the search popup body', () => {
        const root = fragment(topicListModalHtml('Find'))
        expect(root.querySelector('[data-topic-list-target="input"]').placeholder).toBe('Find')
        expect(root.querySelector('[data-topic-list-target="list"]')).not.toBeNull()
        expect(root.querySelector('[data-topic-list-target="close"]')).not.toBeNull()
    })
})
