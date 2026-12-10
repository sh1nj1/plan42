import { createSubscription } from '../services/cable'
import { highlightCodeBlocks } from '../lib/utils/markdown'
import { addTableDownloadButtons } from '../lib/utils/table_download'
import { decorateAttachmentLinks } from '../lib/lexical/attachment_presentation'
import { sanitizeDescriptionHtml } from '../lib/utils/sanitize_description'
import { arrangeSlide, installSlideLayout } from './slide_layout'

// Slide steps for the deck's arrow keys (key names, and legacy key codes).
var ARROW_STEPS = { ArrowRight: 1, 39: 1, ArrowLeft: -1, 37: -1 };

function decorateInitialSlide(contentEl) {
  decorateAttachmentLinks(contentEl);
  highlightCodeBlocks(contentEl);
  addTableDownloadButtons(contentEl);
  arrangeSlide(contentEl);
}

// Puts a fetched slide on screen in place of the one shown.
function renderSlide(contentEl, data) {
  var el = document.createElement('div');
  el.className = 'creative-content';
  el.innerHTML = sanitizeDescriptionHtml(data.description_embedded_html || data.description);
  contentEl.replaceChildren(el);
  highlightCodeBlocks(el);
  addTableDownloadButtons(el);
  arrangeSlide(contentEl);
}

// Names this window in its page turns: the channel sends them back to every
// window of the user, this one included, and a late echo must not turn the
// slide back to where it was.
var windowId = Math.random().toString(36).slice(2);

// Tells the slide chat (modules/slide_chat) which slide is on screen, once its
// content is in place so the chat can quote it. `moved` marks the slide on
// screen at a new position with its content untouched (a refetched list).
function announceSlide(ids, index, moved) {
  var detail = { id: ids[index], index: index, total: ids.length };
  if (moved) detail.moved = true;
  document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: detail }));
}

function updateUrl(idx) {
  var url = new URL(window.location);
  url.searchParams.set('slide', idx);
  history.replaceState(null, '', url);
}

// The URL, counter, link and paging buttons of the slide on screen.
function showPosition(counterEl, linkEl, ids, index) {
  updateUrl(index);
  var prevEl = document.getElementById('slide-prev');
  var nextEl = document.getElementById('slide-next');
  if (prevEl) prevEl.disabled = index <= 0;
  if (nextEl) nextEl.disabled = index >= ids.length - 1;
  if (counterEl) {
    counterEl.textContent = (index + 1) + ' / ' + ids.length;
  }
  if (linkEl) {
    linkEl.href = '/creatives/' + ids[index];
  }
}

// Refetches the slide view's slides into its data attributes (read by
// modules/slide_chat and slide_reveal too). Resolves to the new slide ids, or
// null when they could not be loaded or a newer refetch was started since.
var slideRefetches = 0;
function refetchSlides(container) {
  var generation = ++slideRefetches;
  return fetch('/creatives/' + container.dataset.rootId + '/slide_view.json', { headers: { Accept: 'application/json' } })
    .then(function(r) { return r.ok ? r.json() : null; })
    .then(function(data) {
      if (generation !== slideRefetches || !data?.slide_ids?.length) return null;
      container.dataset.slideIds = data.slide_ids.join(',');
      container.dataset.slideParentIds = data.slide_parent_ids.map(function(id) { return id ?? ''; }).join(',');
      return data.slide_ids;
    })
    .catch(function() { return null; });
}

function installSlideNavigation(turn) {
  document.getElementById('slide-prev')?.addEventListener('click', function() { turn(-1); });
  document.getElementById('slide-next')?.addEventListener('click', function() { turn(1); });

  window.addEventListener('keydown', function(e) {
    // Keys already handled by a focused control (e.g. the chat divider) stay there.
    var step = e.defaultPrevented ? 0 : ARROW_STEPS[e.key || e.keyCode];
    if (!step) return;
    e.preventDefault();
    turn(step);
  });
}

document.addEventListener('DOMContentLoaded', function() {
  var container = document.getElementById('slide-view');
  if (!container?.dataset.slideIds) return;

  var ids = container.dataset.slideIds.split(',').map(function(id) { return parseInt(id, 10); });
  var index = parseInt(container.dataset.initialIndex || '0', 10);
  var rootId = container.dataset.rootId;
  var contentEl = document.getElementById('slide-content');
  var swipeArea = document.getElementById('slide-swipe');
  var counterEl = document.getElementById('slide-counter');
  var linkEl = document.getElementById('slide-goto');
  var captionEl = document.getElementById('slide-caption');
  var timerEl = document.getElementById('slide-timer');
  var startX = null;
  // The slide whose content is on screen; `index` may already point at one
  // still loading. A nonzero initial index starts on the server-rendered root,
  // so nothing requested is on screen until load() renders it.
  var shownId = index > 0 ? null : ids[index];
  var slideSubscription = null;
  var lastScrollLeft = 0;
  var timerStart = null;
  var timerInterval = null;
  // Titles, line spacing and fit-to-screen type (modules/slide_layout).
  var refit = installSlideLayout(container, contentEl);

  if (index > 0) {
    load(index, false);
  } else {
    updateUrl(index);
    // Initial slide is server-rendered (static ERB): re-tokenize its code blocks
    // and attach table download buttons, same as the JS-loaded slides below.
    decorateInitialSlide(contentEl);
    refit();
    announceSlide(ids, index);
  }

  // The slide chat asks for the current slide again after an agent changed it.
  document.addEventListener('slide-view:reload', function() { load(index, false); });
  // A deck's slides changed (modules/slide_approval), e.g. the PDD writer
  // added some after the page loaded: refetch them, staying on this slide.
  document.addEventListener('slide-view:slides-changed', function() {
    refetchSlides(container).then(function(newIds) {
      if (!newIds) return;
      var kept = newIds.indexOf(ids[index]);
      ids = newIds;
      if (kept === -1) return load(Math.min(index, ids.length - 1), false);
      index = kept;
      showPosition(counterEl, linkEl, ids, index);
      // Same slide at a new position: the slide chat labels quotes by index. A
      // slide still loading announces itself once it is on screen.
      if (ids[index] === shownId) announceSlide(ids, index, true);
    });
  });
  // ← / → typed in the slide chat, whose frame keeps the keys from this window.
  document.addEventListener('slide-view:navigate', function(e) { load(index + e.detail.step, true); });
  // A quote selected in the slide chat goes to its slide (modules/slide_reveal).
  document.addEventListener('slide-view:goto', function(e) { load(e.detail.index, true); });

  function load(idx, broadcast) {
    if (idx < 0 || idx >= ids.length) return;
    index = idx;
    showPosition(counterEl, linkEl, ids, index);
    var slideId = ids[idx];
    var url = '/creatives/' + slideId + '.json';
    if (rootId) {
      url += '?root_id=' + rootId;
    }
    fetch(url)
      .then(function(r) { return r.json(); })
      .then(function(data) {
        // Paged on before this slide arrived: the newer request fills the slide.
        // Matched by id, since a refetched slide list can move it (refetchSlides).
        if (ids[index] !== slideId) return;
        renderSlide(contentEl, data);
        shownId = slideId;
        refit();
        if (captionEl) {
          captionEl.textContent = data.prompt || '';
        }
        announceSlide(ids, index);
        requestAnimationFrame(function() {
          container.scrollLeft = 0;
          container.scrollTop = 0;
          lastScrollLeft = 0;
        });
      });
    if (broadcast && slideSubscription) {
      slideSubscription.perform('change', { index: index, sender: windowId });
    }
  }

  function updateTimer() {
    if (!timerEl || timerStart === null) return;
    var elapsedSeconds = Math.floor((Date.now() - timerStart) / 1000);
    var minutes = Math.floor(elapsedSeconds / 60);
    var seconds = elapsedSeconds % 60;
    var formattedMinutes = minutes.toString().padStart(2, '0');
    var formattedSeconds = seconds.toString().padStart(2, '0');
    timerEl.textContent = formattedMinutes + ':' + formattedSeconds;
  }

  function startTimer() {
    if (!timerEl) return;
    timerStart = Date.now();
    updateTimer();
    if (timerInterval) {
      clearInterval(timerInterval);
    }
    timerInterval = setInterval(updateTimer, 1000);
  }

  if (rootId) {
    slideSubscription = createSubscription(
      { channel: 'SlideViewChannel', root_id: rootId },
      {
        received: function(data) {
          if (data.sender === windowId) return;
          if (typeof data.index === 'number' && data.index !== index) {
            load(data.index, false);
          }
        }
      }
    );
    // broadcast initial state
    slideSubscription.perform('change', { index: index, sender: windowId });
  }

  if (swipeArea) {
    swipeArea.addEventListener('touchstart', function(e) {
      startX = e.touches[0].clientX;
    });

    swipeArea.addEventListener('touchend', function(e) {
      if (startX === null) return;
      var dx = e.changedTouches[0].clientX - startX;
      if (Math.abs(dx) > 30) {
        if (dx < 0) {
          load(index + 1, true);
        } else {
          load(index - 1, true);
        }
      }
      startX = null;
    });
  }

  showPosition(counterEl, linkEl, ids, index);

  installSlideNavigation(function(step) { load(index + step, true); });
  startTimer();

  container.addEventListener('scroll', function() {
    if (container.scrollWidth <= container.clientWidth) return;
    var max = container.scrollWidth - container.clientWidth;
    var left = container.scrollLeft;
    if (left === 0 && lastScrollLeft > 0) {
      load(index - 1, true);
    } else if (left >= max && lastScrollLeft < max) {
      load(index + 1, true);
    }
    lastScrollLeft = left;
  });
});
