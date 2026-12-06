import { sanitizeDescriptionHtml } from '../sanitize_description'
import { renderMarkdown } from '../markdown'

test.each([sanitizeDescriptionHtml, renderMarkdown])('%p removes Stimulus bindings from content', (render) => {
  const html = '<span data-controller="example" data-action="click->example#toggle">Text</span>'
  const template = document.createElement('template')
  template.innerHTML = render(html)
  expect(template.content.querySelector('span').outerHTML).toBe('<span>Text</span>')
})

describe('sanitizeDescriptionHtml', () => {
  test('preserves HTML attachment download metadata after client sanitization', () => {
    const html = '<a href="/public-assets/blobs/signed/report.html" download="report.html" data-filesize="42">report.html</a>'
    const container = document.createElement('div')
    container.innerHTML = sanitizeDescriptionHtml(html)
    const link = container.querySelector('a')
    expect(link.getAttribute('href')).toBe('/public-assets/blobs/signed/report.html')
    expect(link.getAttribute('download')).toBe('report.html')
    expect(link.dataset.filesize).toBe('42')
  })

  test('keeps a YouTube embed iframe the server generated', () => {
    const html =
      '<p><iframe src="https://www.youtube.com/embed/dQw4w9WgXcQ" ' +
      'title="YouTube video player" frameborder="0" ' +
      'allow="autoplay; encrypted-media" allowfullscreen></iframe></p>'
    const out = sanitizeDescriptionHtml(html)
    expect(out).toContain('<iframe')
    expect(out).toContain('youtube.com/embed/dQw4w9WgXcQ')
    expect(out).toContain('allowfullscreen')
  })

  test('keeps a youtube-nocookie embed iframe', () => {
    const html =
      '<iframe src="https://www.youtube-nocookie.com/embed/abc123"></iframe>'
    expect(sanitizeDescriptionHtml(html)).toContain('<iframe')
  })

  test('strips a non-YouTube iframe (XSS protection)', () => {
    const html = '<p><iframe src="https://evil.example.com/x"></iframe></p>'
    const out = sanitizeDescriptionHtml(html)
    expect(out).not.toContain('<iframe')
    expect(out).not.toContain('evil.example.com')
  })

  test('strips an iframe pointing at the YouTube watch page (not /embed/)', () => {
    const html =
      '<iframe src="https://www.youtube.com/watch?v=dQw4w9WgXcQ"></iframe>'
    expect(sanitizeDescriptionHtml(html)).not.toContain('<iframe')
  })

  test('strips an iframe with a javascript: src', () => {
    const html = '<iframe src="javascript:alert(1)"></iframe>'
    expect(sanitizeDescriptionHtml(html)).not.toContain('<iframe')
  })

  test('strips script tags', () => {
    const out = sanitizeDescriptionHtml('<p>hi</p><script>alert(1)</script>')
    expect(out).toContain('hi')
    expect(out).not.toContain('<script')
  })

  test('preserves ordinary description markup', () => {
    const html = '<p>Hello <strong>world</strong></p>'
    expect(sanitizeDescriptionHtml(html)).toBe(html)
  })

  test('treats null/undefined as empty string', () => {
    expect(sanitizeDescriptionHtml(null)).toBe('')
    expect(sanitizeDescriptionHtml(undefined)).toBe('')
  })
})

describe('global iframe hook does not leak into the markdown/comment path', () => {
  test('renderMarkdown still strips YouTube iframes when the hook is loaded', async () => {
    // Importing the sanitizer registers a global DOMPurify uponSanitizeElement
    // hook. The comment/markdown sanitizer does not allow <iframe>, so even a
    // trusted YouTube iframe must still be stripped there.
    await import('../sanitize_description')
    const { renderMarkdown } = await import('../markdown')
    const out = renderMarkdown(
      '<p><iframe src="https://www.youtube.com/embed/abc"></iframe></p>'
    )
    expect(out).not.toContain('<iframe')
  })
})
