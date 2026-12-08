import { renderMarkdown } from '../../lib/utils/markdown';
import { isHtmlEmpty } from '../html_content_empty';
import { markdownCreativeCommandRange, openCreativeLinkPicker } from '../creative_link_picker';
import { releaseSlideLock } from './slide_lock';

// The two authoring surfaces: the Lexical rich editor and the advanced
// Markdown textarea. Markdown is canonical storage for both; markdownMode says
// which surface is showing.

export function activateMarkdownMode(session, source) {
  const { contentTypeInput, markdownEditorInput, markdownTextarea, markdownWrapper, editorContainer, markdownPreview, toggleMarkdownBtn } = session;
  releaseSlideLock(session);
  session.markdownMode = true;
  if (contentTypeInput) contentTypeInput.value = 'markdown';
  if (markdownEditorInput) markdownEditorInput.value = 'source';
  if (markdownTextarea) markdownTextarea.value = source || '';
  if (markdownWrapper) markdownWrapper.style.display = '';
  if (editorContainer) editorContainer.style.display = 'none';
  if (markdownPreview) markdownPreview.innerHTML = source ? renderMarkdown(source) : '';
  if (toggleMarkdownBtn) {
    toggleMarkdownBtn.textContent = toggleMarkdownBtn.dataset.labelRichtext || 'Rich Text';
    toggleMarkdownBtn.classList.add('active');
  }
  if (markdownTextarea) markdownTextarea.focus();
}

export function deactivateMarkdownMode(session) {
  const { contentTypeInput, markdownEditorInput, markdownSourceInput, markdownWrapper, editorContainer, toggleMarkdownBtn } = session;
  releaseSlideLock(session);
  session.markdownMode = false;
  if (contentTypeInput) contentTypeInput.value = 'html';
  if (markdownEditorInput) markdownEditorInput.value = '';
  if (markdownSourceInput) markdownSourceInput.value = '';
  if (markdownWrapper) markdownWrapper.style.display = 'none';
  if (editorContainer) editorContainer.style.display = '';
  if (toggleMarkdownBtn) {
    toggleMarkdownBtn.textContent = toggleMarkdownBtn.dataset.labelMarkdown || 'MD';
    toggleMarkdownBtn.classList.remove('active');
  }
}

export function syncMarkdownToForm(session) {
  if (!session.markdownMode) return;
  const md = session.markdownTextarea ? session.markdownTextarea.value : '';
  if (session.markdownSourceInput) session.markdownSourceInput.value = md;
  if (session.descriptionInput) session.descriptionInput.value = renderMarkdown(md);
}

// Primes the hidden fields so the next save stores `markdown` authored by the
// rich surface.
export function markRichMarkdown(session, markdown) {
  if (session.contentTypeInput) session.contentTypeInput.value = 'markdown';
  if (session.markdownSourceInput) session.markdownSourceInput.value = markdown;
  if (session.markdownEditorInput) session.markdownEditorInput.value = 'rich';
}

export function onLexicalChange(session, payload) {
  // Ignore Lexical changes when the textarea is active or the row is a locked slide
  if (session.markdownMode || session.slideLocked) return;
  const html = (payload && payload.html) || '';
  const markdown = (payload && payload.markdown) || '';
  session.descriptionInput.value = html;
  // The rich editor is now a Markdown-canonical surface: persist the Markdown
  // projection (text color/background as normalized <span> fragments) and
  // record that the rich surface authored it, so it reopens in Lexical.
  markRichMarkdown(session, markdown);
  // Mark as dirty if the HTML projection changed from original
  session.isDirty = (html !== session.originalContent);
  session.scheduleSave();
}

export function onMarkdownTextareaInput(session) {
  const { markdownTextarea, markdownPreview } = session;
  const md = markdownTextarea.value;
  syncMarkdownToForm(session);
  session.isDirty = (md !== session.originalContent);
  session.scheduleSave();
  // Debounced live preview
  clearTimeout(session.markdownPreviewTimer);
  session.markdownPreviewTimer = setTimeout(() => {
    if (markdownPreview) markdownPreview.innerHTML = renderMarkdown(md);
  }, 300);

  // Like the toolbar picker, an opened inline picker is a later edit request.
  const triggerRange = markdownCreativeCommandRange(md, markdownTextarea.selectionStart);
  if (triggerRange && openCreativeLinkPicker(markdownTextarea, { triggerRange })) session.editTickets.take();
}

// Switching from Markdown (advanced textarea) → Rich Text. The Markdown
// stays canonical; we only flip the authoring surface to rich so it
// reopens in Lexical, and render it to HTML for the editor view.
async function switchToRichText(session) {
  const confirmMsg = session.toggleMarkdownBtn.dataset.confirmToRichtext;
  if (confirmMsg && !(await session.confirmForCurrent(confirmMsg))) return;
  const md = session.markdownTextarea?.value || '';
  const html = md ? renderMarkdown(md) : '';
  deactivateMarkdownMode(session);
  session.descriptionInput.value = html;
  if (md) markRichMarkdown(session, md);
  session.lexicalEditor.load(html, `creative-switch-${Date.now()}`);
  session.lexicalEditor.focus();
  session.isDirty = true;
  session.scheduleSave();
}

// Switching from Rich Text → Markdown (advanced textarea). Preserve the
// content by seeding the textarea with the rich surface's current
// Markdown projection instead of discarding it.
async function switchToMarkdown(session) {
  const currentHtml = session.descriptionInput.value || '';
  if (!isHtmlEmpty(currentHtml)) {
    const confirmMsg = session.toggleMarkdownBtn.dataset.confirmToMarkdown;
    if (confirmMsg && !(await session.confirmForCurrent(confirmMsg))) return;
  }
  const existingMarkdown = session.markdownSourceInput ? session.markdownSourceInput.value : '';
  activateMarkdownMode(session, existingMarkdown);
  session.isDirty = true;
  session.scheduleSave();
}

function handleMarkdownTextareaKeyDown(session, event) {
  if (event.key === 'Escape') {
    event.preventDefault();
    session.closeByUser();
    return;
  }
  // Shift+Enter → add new sibling (same as Lexical)
  if (event.key === 'Enter' && event.shiftKey) {
    event.preventDefault();
    session.addNew();
  }
}

export function bindMarkdownControls(session) {
  // Markdown toggle button
  if (session.toggleMarkdownBtn) {
    session.toggleMarkdownBtn.addEventListener('click', () => {
      if (session.slideLocked) return;
      return session.markdownMode ? switchToRichText(session) : switchToMarkdown(session);
    });
  }

  // Markdown textarea input handler
  if (session.markdownTextarea) {
    session.markdownTextarea.addEventListener('input', () => onMarkdownTextareaInput(session));
    // Support keyboard shortcuts in markdown textarea
    session.markdownTextarea.addEventListener('keydown', (event) => handleMarkdownTextareaKeyDown(session, event));
  }
}
