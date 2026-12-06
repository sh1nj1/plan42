/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'

// Prism + highlight.js are a lazily loaded chunk. Markdown rendered before it
// arrives must end up identical to markdown rendered after it has loaded.

async function freshMarkdown({ failHighlighter = false } = {}) {
  jest.resetModules()
  if (failHighlighter) {
    jest.unstable_mockModule('../code_highlighter', () => { throw new Error('chunk failed') })
  }
  return import('../markdown')
}

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

function mount(html) {
  const el = document.createElement('div')
  el.innerHTML = html
  document.body.appendChild(el)
  return el
}

afterEach(() => {
  document.body.innerHTML = ''
  jest.restoreAllMocks()
})

describe('lazy code highlighting', () => {
  test('sets Prism to manual mode before Prism loads', async () => {
    await freshMarkdown()
    expect(window.Prism.manual).toBe(true)
  })

  test('a block rendered before the highlighter loads is finished in place', async () => {
    const md = await freshMarkdown()
    const source = '```rb\ndef foo\n  true\nend\n```'
    const el = mount(md.renderMarkdown(source))

    const pending = el.querySelector('code[data-highlight-pending]')
    expect(pending).not.toBeNull()
    expect(el.querySelector('pre').getAttribute('lang')).toBe('ruby')
    expect(el.querySelector('span')).toBeNull()

    await md.loadCodeHighlighter()
    await flush()

    expect(el.innerHTML).toBe(md.renderMarkdown(source))
    expect(el.querySelector('.lexical-token-attr, [class^="lexical-token-"]')).not.toBeNull()
  })

  test('deferred highlighting preserves a streaming cursor outside the code text', async () => {
    const md = await freshMarkdown()
    const source = '```ruby\nx = 1\n```'
    const el = mount(md.renderCommentMarkdown(source))
    const code = el.querySelector('code[data-highlight-pending]')
    const cursor = document.createElement('span')
    cursor.className = 'streaming-cursor'
    cursor.textContent = '▍'
    code.append(cursor)

    await md.loadCodeHighlighter()
    await flush()

    expect(code.lastChild).toBe(cursor)
    cursor.remove()
    expect(el.innerHTML).toBe(md.renderCommentMarkdown(source))
  })

  test('an unlabeled block is content-detected once the highlighter loads', async () => {
    const md = await freshMarkdown()
    const source = '```\nclass Foo < Bar\n  def baz\n    puts "hi"\n  end\nend\n```'
    const el = mount(md.renderCommentMarkdown(source))
    expect(el.querySelector('pre').hasAttribute('lang')).toBe(false)

    await md.loadCodeHighlighter()
    await flush()

    expect(el.innerHTML).toBe(md.renderCommentMarkdown(source))
  })

  test('an undetectable unlabeled block stays plain', async () => {
    const md = await freshMarkdown()
    const source = '```\nhi\n```'
    const el = mount(md.renderMarkdown(source))

    await md.loadCodeHighlighter()
    await flush()

    expect(el.innerHTML).toBe(md.renderMarkdown(source))
    expect(el.querySelector('pre').hasAttribute('lang')).toBe(false)
  })

  test('highlightCodeBlocks skips loading when there is nothing to highlight', async () => {
    const md = await freshMarkdown()
    expect(md.highlightCodeBlocks(null)).toBeUndefined()
    expect(md.highlightCodeBlocks(mount('<p>no code</p>'))).toBeUndefined()
  })

  test('highlightCodeBlocks defers until the highlighter loads', async () => {
    const md = await freshMarkdown()
    const el = mount('<pre lang="ruby"><code>def foo; end</code></pre>')

    await md.highlightCodeBlocks(el)

    expect(el.querySelector('code').dataset.hljsHighlighted).toBe('true')
    expect(el.querySelector('span[class^="lexical-token-"]')).not.toBeNull()
  })

  test('prefetchCodeHighlighter loads the highlighter', async () => {
    const md = await freshMarkdown()
    await md.prefetchCodeHighlighter()
    expect(md.renderMarkdown('```ruby\nx = 1\n```')).not.toContain('data-highlight-pending')
  })

  test('a failed load is logged, leaves plain code, and can be retried', async () => {
    const md = await freshMarkdown({ failHighlighter: true })
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {})
    const el = mount(md.renderMarkdown('```ruby\nx = 1\n```'))
    await flush()

    expect(warn).toHaveBeenCalledWith('Code highlighter failed to load:', expect.any(Error))
    expect(el.querySelector('code').textContent).toBe('x = 1')
    expect(el.querySelector('code[data-highlight-pending]')).not.toBeNull()
    await expect(md.loadCodeHighlighter()).rejects.toThrow('chunk failed')
  })
})
