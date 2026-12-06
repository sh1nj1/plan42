(function() {
  var wizard = document.getElementById('wizard');
  var creativeId = wizard.dataset.creativeId;
  var successMessage = wizard.dataset.successMessage;
  var webhookUrlLabel = wizard.dataset.webhookUrlLabel;
  var webhookSecretLabel = wizard.dataset.webhookSecretLabel;
  var noOrgsMsg = wizard.dataset.noOrgs;
  var noReposMsg = wizard.dataset.noRepos;
  var loadOrgsError = wizard.dataset.loadOrgsError;
  var loadReposError = wizard.dataset.loadReposError;
  var saveErrorMsg = wizard.dataset.saveError;

  var steps = ['organization', 'repositories', 'markdown-sync', 'summary', 'done'];
  var currentStepIndex = 0;
  var selectedOrg = null;
  var selectedRepos = new Set();
  var markdownSyncRepos = new Set();
  var webhookDetails = {};

  var prevBtn = document.getElementById('prev-btn');
  var nextBtn = document.getElementById('next-btn');
  var finishBtn = document.getElementById('finish-btn');
  var errorEl = document.getElementById('wizard-error');
  var footer = document.getElementById('wizard-footer');

  function csrfToken() {
    return document.querySelector('meta[name="csrf-token"]')?.content;
  }

  function showStep(index) {
    currentStepIndex = index;
    steps.forEach(function(s, i) {
      var el = document.getElementById('step-' + s);
      if (el) el.className = 'step' + (i === index ? ' active' : '');
    });

    if (steps[index] === 'done') {
      footer.style.display = 'none';
      return;
    }
    footer.style.display = 'flex';

    prevBtn.style.display = index > 0 ? 'inline-flex' : 'none';

    if (steps[index] === 'summary') {
      nextBtn.style.display = 'none';
      finishBtn.style.display = 'inline-flex';
      updateSummary();
    } else {
      nextBtn.style.display = 'inline-flex';
      finishBtn.style.display = 'none';
      nextBtn.disabled = (steps[index] === 'organization' && !selectedOrg);
    }
  }

  function showError(msg) {
    errorEl.textContent = msg;
    errorEl.style.display = 'block';
  }

  function clearError() {
    errorEl.textContent = '';
    errorEl.style.display = 'none';
  }

  function loadOrganizations() {
    var orgList = document.getElementById('org-list');
    orgList.innerHTML = '<div class="loading">Loading...</div>';

    fetch('/github/account/organizations', { headers: { Accept: 'application/json' } })
      .then(function(r) { return r.json(); })
      .then(function(data) {
        var orgs = data.organizations || [];
        orgList.innerHTML = '';
        if (!orgs.length) {
          orgList.innerHTML = '<p style="padding:0.5em;color:#999;">' + noOrgsMsg + '</p>';
          return;
        }
        orgs.forEach(function(org) {
          var label = document.createElement('label');
          label.className = 'list-item';

          var input = document.createElement('input');
          input.type = 'radio';
          input.name = 'org';
          input.value = org.login;
          input.addEventListener('change', function() {
            selectedOrg = org.login;
            nextBtn.disabled = false;
          });

          var span = document.createElement('span');
          span.textContent = org.name || org.login;

          label.appendChild(input);
          label.appendChild(span);
          orgList.appendChild(label);
        });
      })
      .catch(function() {
        orgList.innerHTML = '';
        showError(loadOrgsError);
      });
  }

  function loadRepositories() {
    var repoList = document.getElementById('repo-list');
    repoList.innerHTML = '<div class="loading">Loading...</div>';

    var params = new URLSearchParams({ organization: selectedOrg });
    if (creativeId) params.append('creative_id', creativeId);

    fetch('/github/account/repositories?' + params.toString(), { headers: { Accept: 'application/json' } })
      .then(function(r) { return r.json(); })
      .then(function(data) {
        var repos = data.repositories || [];
        repoList.innerHTML = '';
        if (!repos.length) {
          repoList.innerHTML = '<p style="padding:0.5em;color:#999;">' + noReposMsg + '</p>';
          return;
        }
        repos.forEach(function(repo) {
          var label = document.createElement('label');
          label.className = 'list-item';

          var input = document.createElement('input');
          input.type = 'checkbox';
          input.value = repo.full_name;
          input.checked = selectedRepos.has(repo.full_name) || repo.selected;
          if (input.checked) selectedRepos.add(repo.full_name);
          input.addEventListener('change', function() {
            if (input.checked) {
              selectedRepos.add(repo.full_name);
            } else {
              selectedRepos.delete(repo.full_name);
            }
          });

          var span = document.createElement('span');
          span.textContent = repo.full_name;

          label.appendChild(input);
          label.appendChild(span);
          repoList.appendChild(label);
        });
      })
      .catch(function() {
        repoList.innerHTML = '';
        showError(loadReposError);
      });
  }

  function populateMarkdownSync() {
    var syncList = document.getElementById('markdown-sync-list');
    syncList.innerHTML = '';
    var repos = Array.from(selectedRepos);
    if (!repos.length) {
      syncList.innerHTML = '<p style="padding:0.5em;color:#999;">No repositories selected.</p>';
      return;
    }
    repos.forEach(function(fullName) {
      var label = document.createElement('label');
      label.className = 'list-item';

      var input = document.createElement('input');
      input.type = 'checkbox';
      input.value = fullName;
      input.checked = markdownSyncRepos.has(fullName);
      input.addEventListener('change', function() {
        if (input.checked) {
          markdownSyncRepos.add(fullName);
        } else {
          markdownSyncRepos.delete(fullName);
        }
      });

      var span = document.createElement('span');
      span.textContent = fullName + ' — Markdown Sync';

      label.appendChild(input);
      label.appendChild(span);
      syncList.appendChild(label);
    });
  }

  function updateSummary() {
    var summaryList = document.getElementById('summary-repos');
    var summaryEmpty = document.getElementById('summary-empty');
    var instructions = document.getElementById('webhook-instructions');
    summaryList.innerHTML = '';

    var repos = Array.from(selectedRepos);
    if (!repos.length) {
      summaryEmpty.style.display = 'block';
      if (instructions) instructions.style.display = 'none';
      return;
    }
    summaryEmpty.style.display = 'none';
    if (instructions) instructions.style.display = 'block';

    repos.forEach(function(fullName) {
      var li = document.createElement('li');
      var strong = document.createElement('strong');
      strong.textContent = fullName;
      li.appendChild(strong);

      var details = webhookDetails[fullName];
      if (details) {
        if (details.url) {
          var urlDiv = document.createElement('div');
          urlDiv.className = 'webhook-detail';
          urlDiv.innerHTML = '<span style="font-weight:600;">' + webhookUrlLabel + ': </span><code>' + details.url + '</code>';
          li.appendChild(urlDiv);
        }
        if (details.secret) {
          var secretDiv = document.createElement('div');
          secretDiv.className = 'webhook-detail';
          secretDiv.innerHTML = '<span style="font-weight:600;">' + webhookSecretLabel + ': </span><code>' + details.secret + '</code>';
          li.appendChild(secretDiv);
        }
      }
      summaryList.appendChild(li);
    });
  }

  function saveSelection() {
    clearError();
    var markdownSync = {};
    Array.from(selectedRepos).forEach(function(repo) {
      markdownSync[repo] = markdownSyncRepos.has(repo);
    });
    var payload = { repositories: Array.from(selectedRepos), markdown_sync: markdownSync };

    fetch('/github/creatives/' + creativeId + '/integration', {
      method: 'PATCH',
      headers: {
        'Content-Type': 'application/json',
        'X-CSRF-Token': csrfToken()
      },
      body: JSON.stringify(payload)
    })
      .then(function(r) { return r.json().then(function(body) { return { ok: r.ok, body: body }; }); })
      .then(function(result) {
        if (!result.ok) {
          showError(result.body.error || saveErrorMsg);
          return;
        }
        webhookDetails = result.body.webhooks || {};

        // Notify parent window and show done step
        notifyParent();
        showStep(steps.indexOf('done'));
      })
      .catch(function() {
        showError(saveErrorMsg);
      });
  }

  function notifyParent() {
    try {
      if (window.opener) {
        window.opener.postMessage({ type: 'githubConnected' }, window.location.origin);
      }
    } catch (e) {
      // Ignore cross-origin errors
    }
  }

  // Navigation
  prevBtn.addEventListener('click', function() {
    clearError();
    if (currentStepIndex > 0) {
      showStep(currentStepIndex - 1);
      if (steps[currentStepIndex] === 'repositories') loadRepositories();
    }
  });

  nextBtn.addEventListener('click', function() {
    clearError();
    var nextIndex = currentStepIndex + 1;
    showStep(nextIndex);
    if (steps[nextIndex] === 'repositories') loadRepositories();
    if (steps[nextIndex] === 'markdown-sync') populateMarkdownSync();
  });

  finishBtn.addEventListener('click', function() {
    saveSelection();
  });

  document.getElementById('close-btn').addEventListener('click', function() {
    window.close();
  });

  // Initial load
  loadOrganizations();
})();
