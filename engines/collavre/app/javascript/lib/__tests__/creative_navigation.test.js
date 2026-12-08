import { creativeNavigator, quotedCreativeIds, registerCreativeNavigator } from '../creative_navigation'

describe('registerCreativeNavigator', () => {
  test('registers a navigator until it unregisters itself', () => {
    const first = { reveal: () => true, clear: () => {} }
    const second = { reveal: () => true, clear: () => {} }
    const unregisterFirst = registerCreativeNavigator(first)
    expect(creativeNavigator()).toBe(first)

    const unregisterSecond = registerCreativeNavigator(second)
    unregisterFirst()
    expect(creativeNavigator()).toBe(second)

    unregisterSecond()
    expect(creativeNavigator()).toBeNull()
  })
})

describe('quotedCreativeIds', () => {
  test('anchored creatives first, then the targeted creative, once each', () => {
    expect(quotedCreativeIds([
      { kind: 'creative', ranges: [ { id: 5 }, { id: 6 } ], scopeId: 4 },
      { kind: 'creative', ranges: [ { id: 6 } ], scopeId: 4 },
      { kind: 'creative', scopeId: null },
      { kind: 'creative', ranges: [ { id: '' } ] },
      { kind: 'comment', ranges: [ { id: 70 } ], scopeId: 70 },
    ])).toEqual([ '5', '6', '4' ])
  })

  test('nothing for chat-message quotes', () => {
    expect(quotedCreativeIds([ { kind: 'comment', scopeId: 70 } ])).toEqual([])
  })
})
