// Loaded before application.js so shared chunks cannot register Turbo first.
window.addEventListener('popstate', event => {
  window.dispatchEvent(new CustomEvent('collavre:before-popstate', { detail: event }))
})
