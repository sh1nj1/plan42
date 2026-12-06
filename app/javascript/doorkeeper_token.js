// Doorkeeper token copy functionality
// Handles copying access tokens and closing the token modal
import { alertDialog } from "collavre/lib/utils/dialog"

function showCopyFeedback(btn, success) {
  if (!btn) return
  btn.dataset.originalText ||= btn.innerText
  btn.innerText = success ? 'Copied!' : 'Failed'
  clearTimeout(btn._copyFeedbackTimer)
  btn._copyFeedbackTimer = setTimeout(function() {
    btn.innerText = btn.dataset.originalText
  }, 2000)
}

function copyToken() {
  const tokenElement = document.getElementById('generated-token')
  if (!tokenElement) return

  const tokenText = tokenElement.innerText.trim()
  const btn = document.querySelector('#token-modal [data-action="copy-token"]')

  // Feature detection for clipboard API
  if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
    navigator.clipboard.writeText(tokenText).then(function() {
      showCopyFeedback(btn, true)
    }, function() {
      // Clipboard API failed, try fallback
      copyTokenFallback(tokenText, btn)
    })
  } else {
    // No clipboard API, use fallback
    copyTokenFallback(tokenText, btn)
  }
}

function copyTokenFallback(text, btn) {
  // Fallback for non-secure contexts or older browsers
  const textarea = document.createElement('textarea')
  textarea.value = text
  textarea.style.position = 'fixed'
  textarea.style.opacity = '0'
  document.body.appendChild(textarea)
  textarea.select()
  try {
    const success = document.execCommand('copy')
    showCopyFeedback(btn, success)
    if (!success) {
      console.error('execCommand copy returned false')
    }
  } catch (err) {
    showCopyFeedback(btn, false)
    console.error('Could not copy text: ', err)
  }
  document.body.removeChild(textarea)
}

function closeTokenModal() {
  const modal = document.getElementById('token-modal')
  if (modal) {
    modal.style.display = 'none'
  }
}

// Make functions available globally for use in views
if (typeof window !== 'undefined') {
  window.copyToken = copyToken
  window.closeTokenModal = closeTokenModal
}

function setupTokenModalListeners() {
  const copyBtn = document.querySelector('#token-modal [data-action="copy-token"]')
  if (copyBtn) {
    // Use onclick assignment to avoid duplicate listeners on Turbo cache restore
    copyBtn.onclick = copyToken
  }

  const closeBtn = document.querySelector('#token-modal [data-action="close-modal"]')
  if (closeBtn) {
    // Use onclick assignment to avoid duplicate listeners on Turbo cache restore
    closeBtn.onclick = closeTokenModal
  }
}

function setupViewTokenListeners() {
  var csrfToken = document.querySelector('meta[name="csrf-token"]')
  var token = csrfToken ? csrfToken.getAttribute('content') : ''

  document.querySelectorAll('[data-action="show-token"]').forEach(function(btn) {
    btn.onclick = function() {
      var url = btn.getAttribute('data-token-url')
      fetch(url, {
        method: 'POST',
        headers: {
          'Accept': 'application/json',
          'X-CSRF-Token': token
        }
      })
        .then(function(res) {
          if (!res.ok) throw new Error('Failed to fetch token')
          return res.json()
        })
        .then(function(data) {
          if (data.token) {
            document.getElementById('generated-token').textContent = data.token
            var modal = document.getElementById('token-modal')
            modal.style.display = 'flex'
          }
        })
        .catch(function() {
          alertDialog('Could not retrieve token.')
        })
    }
  })
}

// Set up event listeners on turbo:load for Turbo-driven navigation
document.addEventListener('turbo:load', function() {
  setupTokenModalListeners()
  setupViewTokenListeners()
})

// Also handle initial page load for non-Turbo pages
if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', function() {
    setupTokenModalListeners()
    setupViewTokenListeners()
  })
} else {
  setupTokenModalListeners()
  setupViewTokenListeners()
}
