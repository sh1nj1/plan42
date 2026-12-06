import Prism from 'prismjs'
import { highlightCode, resolveCodeLanguage } from '../code_highlighter'

// Token-stream edge cases of the shared Prism → `lexical-token-*` flattener.
describe('code_highlighter', () => {
  beforeAll(() => {
    Prism.languages.lazytest = {
      prefix: { pattern: /^[+-]/m, alias: 'inserted' },
      unchanged: { pattern: /^ .+$/m, inside: { keyword: /\bdef\b/ } },
      comment: { pattern: /#.*/, inside: { keyword: /TODO/ } },
    }
  })

  test('renders an unknown language as escaped plain text', () => {
    expect(highlightCode('<a>', 'nope')).toBe('&lt;a&gt;')
    expect(highlightCode('<a>', '')).toBe('&lt;a&gt;')
  })

  test('splits tokens on tabs and newlines like the editor', () => {
    expect(highlightCode('#\tx', 'lazytest')).toBe(
      '<span class="lexical-token-comment">#</span>\t<span class="lexical-token-comment">x</span>'
    )
  })

  test('uses the alias for diff prefixes and drops the unchanged wrapper', () => {
    const html = highlightCode('+\n def x', 'lazytest')
    expect(html).toContain('lexical-token-inserted')
    expect(html).toContain('<span class="lexical-token-keyword">def</span>')
    expect(html).not.toContain('unchanged')
  })

  test('resolves explicit labels verbatim and detects unlabeled code', () => {
    expect(resolveCodeLanguage('anything', 'rb')).toBe('ruby')
    expect(resolveCodeLanguage('x', '')).toBe('')
  })
})
