// A slide imported from PowerPoint (or written by an agent) is `.ppt-slide`
// HTML whose layout lives in positioned elements and data-ppt-format. Lexical
// cannot represent either, so loading it into the rich editor and saving would
// keep only the text paragraphs and permanently destroy the layout. Such a
// creative opens with its description locked behind a notice; progress, type,
// moves and the other row actions keep working, and every save resends the
// stored description unchanged.

export function isSlideHtml(html) {
  if (!html || !html.includes('ppt-slide')) return false;
  // Parse into an inert document: nothing is inserted into the live page.
  const doc = new DOMParser().parseFromString(html, 'text/html');
  return doc.querySelector('.ppt-slide') !== null;
}

function setSurfacesHidden(session, locked) {
  const { editorContainer, markdownWrapper, toggleMarkdownBtn, slideNotice } = session;
  if (editorContainer) editorContainer.style.display = locked ? 'none' : '';
  if (markdownWrapper && locked) markdownWrapper.style.display = 'none';
  if (toggleMarkdownBtn) toggleMarkdownBtn.style.display = locked ? 'none' : '';
  if (slideNotice) slideNotice.style.display = locked ? '' : 'none';
}

// Keeps the stored description (and its Markdown source, for agent-written
// slides) in the hidden fields so a progress or type save writes it back as is.
function preserveStoredDescription(session, data, content) {
  const markdown = data.content_type === 'markdown';
  session.descriptionInput.value = content;
  if (session.contentTypeInput) session.contentTypeInput.value = markdown ? 'markdown' : 'html';
  if (session.markdownSourceInput) session.markdownSourceInput.value = markdown ? (data.markdown_source || '') : '';
  if (session.markdownEditorInput) session.markdownEditorInput.value = markdown ? (data.markdown_editor || 'source') : '';
}

// Returns true when `content` is a slide and the description is now locked.
export function lockSlideDescription(session, data, content) {
  if (!isSlideHtml(content)) return false;
  session.slideLocked = true;
  session.markdownMode = false;
  preserveStoredDescription(session, data, content);
  setSurfacesHidden(session, true);
  return true;
}

// Called whenever a regular editing surface is activated.
export function releaseSlideLock(session) {
  if (!session.slideLocked) return;
  session.slideLocked = false;
  setSurfacesHidden(session, false);
}

// Focus the description surface, or the notice while the slide is locked so
// keyboard shortcuts on the open row keep working without mounting Lexical.
export function focusDescription(session, method = 'focus') {
  if (session.slideLocked) {
    session.slideNotice?.focus();
    return;
  }
  const editor = session.lexicalEditor;
  (editor[method] ? editor[method] : editor.focus).call(editor);
}

export function bindSlideNotice(session) {
  session.slideNotice?.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    session.closeByUser();
  });
}
