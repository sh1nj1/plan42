/** @jest-environment jsdom */
import { blockText, collectBlocks, hashText, resolveAnchor, UI_CLASS } from '../inline_thread_blocks'

function content(html) {
  document.body.innerHTML = `<div class="comment-content">${html}</div>`
  return document.body.firstElementChild
}

afterEach(() => { document.body.innerHTML = '' })

describe('hashText', () => {
  test('is a stable 8 digit hex of the text', () => {
    expect(hashText('')).toBe('811c9dc5')
    expect(hashText('a')).toBe('e40c292c')
    expect(hashText('beta')).toMatch(/^[0-9a-f]{8}$/)
    expect(hashText('beta')).not.toBe(hashText('gamma'))
  })
})

describe('collectBlocks', () => {
  test('keys paragraphs, headings, code, list items, nested items and table rows by path and text', () => {
    const body = content(`
      <h2>Plan</h2>
      <p>Intro</p>
      <ul>
        <li>one</li>
        <li>two <button>💬 1</button><ol><li>nested</li></ol></li>
      </ul>
      <p>Outro</p>
      <pre><code>code()</code></pre>
      <hr>
      <div class="table-wrap"><table><thead><tr><th>h</th></tr></thead><tbody><tr><td>r1</td></tr><tr><td>r2</td></tr></tbody></table></div>
      <table><tbody><tr><td>plain</td></tr></tbody></table>
      <x-custom>skipped</x-custom>
      <div class="${UI_CLASS}">panel text</div>`)

    const blocks = collectBlocks(body)

    expect(blocks.map(block => block.path)).toEqual([
      'h21', 'p1', 'ul1/li1', 'ul1/li2', 'ul1/li2/ol1/li1', 'p2', 'pre1', 'div1/tr1', 'div1/tr2', 'table1/tr1',
    ])
    expect(blocks.map(block => block.text)).toEqual([
      'Plan', 'Intro', 'one', 'two', 'nested', 'Outro', 'code()', 'r1', 'r2', 'plain',
    ])
    expect(blocks[3].key).toBe(`ul1/li2:${hashText('two')}`)
    expect(blocks[3].element.tagName).toBe('LI')
    expect(blocks[7].element.tagName).toBe('TR')
  })

  test('ignores non-item children of a list and blocks without text', () => {
    const body = content('<ul><template></template><li> </li><li>kept</li></ul><p>   </p>')
    expect(collectBlocks(body).map(block => block.path)).toEqual(['ul1/li2'])
  })

  test('treats a single-line message as one block and an empty one as none', () => {
    const line = content('just <strong>one</strong> line')
    expect(collectBlocks(line)).toEqual([
      { element: line, path: 'p1', hash: hashText('just one line'), text: 'just one line', key: `p1:${hashText('just one line')}` },
    ])
    expect(collectBlocks(content(''))).toEqual([])
  })
})

describe('blockText', () => {
  test('skips controls and thread UI but keeps the text around them', () => {
    const body = content(`<p>keep <input value="x"><span class="${UI_CLASS}">ui</span> this</p>`)
    expect(blockText(body.firstElementChild)).toBe('keep this')
  })
})

describe('resolveAnchor', () => {
  const blocks = [
    { key: 'p1:aaaaaaaa', path: 'p1', hash: 'aaaaaaaa' },
    { key: 'p2:bbbbbbbb', path: 'p2', hash: 'bbbbbbbb' },
    { key: 'p3:bbbbbbbb', path: 'p3', hash: 'bbbbbbbb' },
  ]

  test('prefers the exact key', () => {
    expect(resolveAnchor('p2:bbbbbbbb', blocks)).toBe(blocks[1])
  })

  test('follows text that moved when it is unique', () => {
    expect(resolveAnchor('p9:aaaaaaaa', blocks)).toBe(blocks[0])
  })

  test('falls back to the path when the text changed or is ambiguous', () => {
    expect(resolveAnchor('p1:cccccccc', blocks)).toBe(blocks[0])
    expect(resolveAnchor('p1:bbbbbbbb', blocks)).toBe(blocks[0])
  })

  test('is null when neither text nor path is left', () => {
    expect(resolveAnchor('ul1/li9:cccccccc', blocks)).toBeNull()
    expect(resolveAnchor(undefined, blocks)).toBeNull()
  })
})
