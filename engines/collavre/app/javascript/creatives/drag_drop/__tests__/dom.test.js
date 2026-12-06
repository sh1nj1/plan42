/** @jest-environment jsdom */
import { moveBlockAfter } from '../dom'

describe('moveBlockAfter', () => {
  test.each([true, false])('keeps children after the moved row (already adjacent: %s)', (adjacent) => {
    document.body.innerHTML = `
      <div id="creatives">
        <creative-tree-row creative-id="target"></creative-tree-row>
        ${adjacent ? '' : '<creative-tree-row creative-id="other"></creative-tree-row>'}
        <creative-tree-row creative-id="source"></creative-tree-row>
        <div id="creative-children-source" class="creative-children"></div>
      </div>
    `
    const tree = document.getElementById('creatives')
    const target = tree.querySelector('[creative-id="target"]')
    const source = tree.querySelector('[creative-id="source"]')
    const children = document.getElementById('creative-children-source')

    moveBlockAfter(source, children, target)

    expect(target.nextElementSibling).toBe(source)
    expect(source.nextElementSibling).toBe(children)
  })
})
