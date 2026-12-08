import ReviewQuotesStore from '../review_quotes_store'

describe('ReviewQuotesStore', () => {
  let store

  beforeEach(() => {
    store = new ReviewQuotesStore()
  })

  describe('add / remove', () => {
    test('adds a quote and sets it active', () => {
      const q = store.add(1, 'hello world')
      expect(store.count).toBe(1)
      expect(store.activeId).toBe(q.id)
      expect(q.type).toBe('review')
      expect(q.feedback).toBe('')
    })

    test('removes a quote', () => {
      const q = store.add(1, 'text')
      store.remove(q.id)
      expect(store.isEmpty).toBe(true)
      expect(store.activeId).toBeNull()
    })
  })

  describe('feedback', () => {
    test('saves feedback for active quote', () => {
      const q = store.add(1, 'text')
      store.saveActiveFeedback('my feedback')
      expect(q.feedback).toBe('my feedback')
    })

    test('commit deactivates', () => {
      store.add(1, 'text')
      store.commitActive('feedback')
      expect(store.hasActive).toBe(false)
    })
  })

  describe('saveTextarea', () => {
    test('keeps the active quote feedback, else the overall comment', () => {
      store.saveTextarea('ignored while empty')
      expect(store.summary).toBe('')

      const q = store.add(1, 'text')
      store.saveTextarea('quote feedback')
      expect(q.feedback).toBe('quote feedback')
      expect(store.summary).toBe('')

      store.commitActive('quote feedback')
      store.saveTextarea('overall')
      expect(store.summary).toBe('overall')
    })

    test('forgets the overall comment once no quote is left', () => {
      const q = store.add(1, 'text')
      store.add(2, 'other')
      store.commitActive('')
      store.saveTextarea('overall')
      store.remove(q.id)
      expect(store.summary).toBe('overall')
      store.clear()
      expect(store.summary).toBe('')

      const last = store.add(3, 'last')
      store.commitActive('')
      store.saveTextarea('overall')
      store.remove(last.id)
      expect(store.summary).toBe('')
    })
  })

  describe('toggleType', () => {
    test('toggles between review and question', () => {
      const q = store.add(1, 'text')
      store.toggleType(q.id)
      expect(q.type).toBe('question')
      store.toggleType(q.id)
      expect(q.type).toBe('review')
    })
  })

  describe('buttonState', () => {
    test('normal when empty', () => {
      expect(store.buttonState).toBe('normal')
    })

    test('add when active review', () => {
      store.add(1, 'text')
      expect(store.buttonState).toBe('add')
    })

    test('send-question when active question', () => {
      const q = store.add(1, 'text')
      store.toggleType(q.id)
      expect(store.buttonState).toBe('send-question')
    })

    test('send-review when no active', () => {
      store.add(1, 'text')
      store.commitActive('')
      expect(store.buttonState).toBe('send-review')
    })
  })

  describe('buildContent', () => {
    test('builds markdown with quotes and summary', () => {
      const q1 = store.add(1, 'quote one')
      store.commitActive('feedback one')
      store.add(2, 'quote two')
      store.commitActive('feedback two')

      const md = store.buildContent('summary text')
      expect(md).toContain('> quote one')
      expect(md).toContain('feedback one')
      expect(md).toContain('> quote two')
      expect(md).toContain('feedback two')
      expect(md).toContain('---')
      expect(md).toContain('summary text')
    })

    test('question prefix', () => {
      const q = store.add(1, 'why?')
      store.toggleType(q.id)
      const md = store.buildContent('')
      expect(md).toContain('> ❓ why?')
    })
  })

  describe('backup / restore', () => {
    test('restores quotes after backup', () => {
      store.add(1, 'text')
      store.backup('saved textarea')
      // Simulate what happens after send: quotes are manually emptied
      // but backup remains (clear() also wipes backup, so avoid it here)
      store._quotes = []
      store._activeId = null
      expect(store.isEmpty).toBe(true)

      const restored = store.restore()
      expect(restored).toBe('saved textarea')
      expect(store.count).toBe(1)
    })
  })

  describe('creative (document-mode) quotes', () => {
    test('add defaults to a review quote with no creative', () => {
      const q = store.add(1, 'text')
      expect(q).toMatchObject({ commentId: 1, creativeId: null, label: '', type: 'review', ranges: [] })
      expect(store.creativeQuotes).toEqual([])
    })

    test('add accepts a question type', () => {
      expect(store.add(1, 'text', { type: 'question' }).type).toBe('question')
    })

    test('add coerces unknown types to review', () => {
      expect(store.add(1, 'text', { type: 'bogus' }).type).toBe('review')
    })

    test('a creative quote drops the comment id and keeps creative + label', () => {
      const q = store.add(5, 'passage', { creativeId: '11', label: 'Intro' })
      expect(q).toMatchObject({ commentId: null, creativeId: '11', label: 'Intro', type: 'review' })
    })

    test('add keeps where the quote sits in its source', () => {
      const ranges = [{ id: 11, start: 2, end: 9 }]
      expect(store.add(null, 'passage', { creativeId: '11', ranges }).ranges).toBe(ranges)
    })

    test('creativeQuotes only sees creative quotes', () => {
      store.add(1, 'message')
      const c = store.add(null, 'passage', { creativeId: '11' })
      expect(store.creativeQuotes).toEqual([c])
    })
  })

  describe('suspend / resume', () => {
    test('sets the quotes aside and brings them back with the active feedback', () => {
      const q = store.add(null, 'slide', { creativeId: '11' })
      expect(store.suspend('Shorten it')).toBe(true)
      expect(store.isEmpty).toBe(true)
      expect(store.isSuspended).toBe(true)
      expect(store.suspend('again')).toBe(false)

      expect(store.resume()).toBe('Shorten it')
      expect(store.quotes).toEqual([q])
      expect(store.activeId).toBe(q.id)
      expect(store.isSuspended).toBe(false)
      expect(store.resume()).toBeNull()
    })

    test('discards a set-aside review for good', () => {
      store.add(null, 'slide', { creativeId: '11' })
      store.suspend('Shorten it')

      store.discardSuspended()

      expect(store.isSuspended).toBe(false)
      expect(store.holdsReview).toBe(false)
      expect(store.resume()).toBeNull()
    })

    test('brings back the overall comment when no quote was active', () => {
      store.add(null, 'slide', { creativeId: '11' })
      store.commitActive('Shorten it')
      store.suspend('Overall')
      expect(store.resume()).toBe('Overall')
      expect(store.summary).toBe('Overall')
    })

    test('without textarea text keeps the feedback it already had', () => {
      store.add(null, 'slide', { creativeId: '11' })
      store.saveActiveFeedback('Shorten it')
      store.suspend()
      expect(store.resume()).toBe('Shorten it')
    })

    test('has nothing to set aside when empty', () => {
      expect(store.suspend('text')).toBe(false)
      expect(store.isSuspended).toBe(false)
    })

    test('holds a review while quotes are present or set aside', () => {
      expect(store.holdsReview).toBe(false)
      store.add(null, 'slide', { creativeId: '11' })
      expect(store.holdsReview).toBe(true)
      store.suspend()
      expect(store.isEmpty).toBe(true)
      expect(store.holdsReview).toBe(true)
      store.resume()
      store.clear()
      expect(store.holdsReview).toBe(false)
    })
  })
})

