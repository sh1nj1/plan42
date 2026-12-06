import { alertDialog, confirmDialog } from "collavre/lib/utils/dialog";

let plansTimelineScriptInitialized = false;

if (!plansTimelineScriptInitialized) {
  plansTimelineScriptInitialized = true;

  function initPlansTimeline(container) {
    if (!container || container.dataset.initialized) return;
    container.dataset.initialized = 'true';

    var plans = [];
    try { plans = JSON.parse(container.dataset.plans || '[]'); } catch (e) { }
    plans = plans.map(function (p) {
      if (p.start_date) {
        p.start_date = new Date(p.start_date);
      }
      p.created_at = new Date(p.created_at);
      p.target_date = new Date(p.target_date);
      return p;
    });

    var dayWidth = 80;
    var rowHeight = 26;
    var startDate = new Date(container.dataset.startDate || new Date());
    var endDate = new Date(container.dataset.endDate || new Date());
    container.dataset.lastLoadedDate = new Date().toISOString().slice(0, 10);

    // "Registered" chip: when on, the timeline also draws creatives at their
    // created_at. Default-off, so registrations are fetched lazily on toggle.
    var registrationsEnabled = container.dataset.registrations === 'true';
    // "Modified" chip: same idea, drawing modified creatives at their updated_at.
    var modificationsEnabled = container.dataset.modifications === 'true';

    var scroll = document.createElement('div');
    scroll.className = 'timeline-scroll';
    container.appendChild(scroll);

    function dayDiff(d1, d2) {
      return Math.round((d1 - d2) / 86400000);
    }

    function createDay(date) {
      var el = document.createElement('div');
      el.className = 'timeline-day';
      el.dataset.date = date.toISOString().slice(0, 10);
      const label = document.createElement('div');
      label.className = 'day-label';
      label.textContent = (date.getMonth() + 1) + '/' + date.getDate();
      el.appendChild(label);
      return el;
    }

    function renderDays(from, to, prepend) {
      var date = new Date(from);
      if (prepend) {
        var days = [];
        while (date <= to) {
          days.push(createDay(new Date(date)));
          date.setDate(date.getDate() + 1);
        }
        for (var i = days.length - 1; i >= 0; i--) {
          scroll.insertBefore(days[i], scroll.firstChild);
        }
      } else {
        while (date <= to) {
          var el = createDay(new Date(date));
          scroll.appendChild(el);
          date.setDate(date.getDate() + 1);
        }
      }
    }

    var planEls = [];

    function createPlanBar(plan, idx) {
      var el = document.createElement('div');
      el.className = 'plan-bar';
      if (plan.type === 'registration') el.className += ' plan-bar--registration';
      else if (plan.type === 'modification') el.className += ' plan-bar--modification';
      el.dataset.path = plan.path;
      el.dataset.id = plan.id;
      var startDateValue = plan.start_date || plan.created_at;
      var left = dayDiff(startDateValue, startDate) * dayWidth;
      var width = (dayDiff(plan.target_date, startDateValue) + 1) * dayWidth;
      el.style.left = left + 'px';
      el.style.top = (idx * rowHeight + 40) + 'px';
      el.style.width = width + 'px';

      var prog = document.createElement('div');
      prog.className = 'plan-progress';
      prog.style.width = (plan.progress * 100) + '%';
      el.appendChild(prog);

      var label = document.createElement('span');
      label.className = 'plan-label';
      label.textContent = plan.name + ' ' + Math.round(plan.progress * 100) + '%';
      el.appendChild(label);

      if (plan.deletable) {
        var del = document.createElement('button');
        del.type = 'button';
        del.textContent = '×';
        del.className = 'delete-plan-btn';
        el.appendChild(del);
        del.addEventListener('click', async function (e) {
          e.stopPropagation();
          if (!(await confirmDialog(container.dataset.deleteConfirm, { danger: true }))) return;
          var deleteUrl;
          if (String(plan.id).indexOf('calendar_event_') === 0) {
            deleteUrl = '/calendar_events/' + String(plan.id).replace('calendar_event_', '');
          } else {
            deleteUrl = '/plans/' + plan.id;
          }
          fetch(deleteUrl, {
            method: 'DELETE',
            headers: {
              'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content,
              Accept: 'application/json'
            }
          }).then(function (r) {
            if (r.ok) {
              var idx = planEls.findIndex(function (item) { return item.plan.id === plan.id; });
              if (idx > -1) {
                planEls[idx].el.remove();
                planEls.splice(idx, 1);
              }
              plans = plans.filter(function (p) { return p.id !== plan.id; });
              updatePlanPositions();
            } else {
              window.location.reload();
            }
          });
        });
      }

      el.addEventListener('click', function () {
        if (plan.path) {
          window.location.href = plan.path;
        }
      });

      return el;
    }

    function addPlan(plan) {
      plans.push(plan);
      var el = createPlanBar(plan, planEls.length);
      scroll.appendChild(el);
      planEls.push({ el: el, plan: plan });
      updatePlanPositions();
    }

    function renderPlans() {
      plans.forEach(function (plan, idx) {
        var el = createPlanBar(plan, idx);
        scroll.appendChild(el);
        planEls.push({ el: el, plan: plan });
      });
    }

    function updatePlanPositions() {
      var visibleWidth = dayDiff(endDate, startDate) * dayWidth;
      planEls.forEach(function (item, idx) {
        var plan = item.plan;
        var startDateValue = plan.start_date || plan.created_at;
        var left = dayDiff(startDateValue, startDate) * dayWidth;
        var width = (dayDiff(plan.target_date, startDateValue) + 1) * dayWidth;
        var right = left + width;

        if (right < 0 || left > visibleWidth) {
          item.el.style.display = 'none';
          return;
        }

        item.el.style.display = '';
        item.el.style.left = left + 'px';
        item.el.style.top = (idx * rowHeight + 40) + 'px';
        item.el.style.width = width + 'px';

        var label = item.el.querySelector('.plan-label');
        var viewLeft = container.scrollLeft;
        var labelLeft = Math.max(viewLeft, left) - left + 2;
        label.style.left = labelLeft + 'px';
      });
    }

    function extendLeft(n) {
      startDate.setDate(startDate.getDate() - n);
      renderDays(startDate, new Date(startDate.getTime() + (n - 1) * 86400000), true);
      updatePlanPositions();
      container.scrollLeft += n * dayWidth;
    }

    function extendRight(n) {
      var from = new Date(endDate.getTime() + 86400000);
      endDate.setDate(endDate.getDate() + n);
      renderDays(from, endDate, false);
      updatePlanPositions();
    }

    renderDays(startDate, endDate, false);
    renderPlans();
    updatePlanPositions();

    var loadSeq = 0;
    function loadPlans(centerDate) {
      var dateStr = centerDate.toISOString().slice(0, 10);
      if (container.dataset.lastLoadedDate === dateStr) return;
      container.dataset.lastLoadedDate = dateStr;
      var listArea = document.getElementById('plans-list-area')
      var basePlansUrl = (listArea && listArea.dataset.plansUrl) || '/plans.json'
      var separator = basePlansUrl.indexOf('?') >= 0 ? '&' : '?'
      var requestUrl = basePlansUrl + separator + 'date=' + dateStr
      if (registrationsEnabled) requestUrl += '&registrations=1'
      if (modificationsEnabled) requestUrl += '&modifications=1'
      // Discard out-of-order responses: a slower registrations fetch must not
      // overwrite the result of a later request (e.g. rapid chip on/off).
      var seq = ++loadSeq;
      fetch(requestUrl)
        .then(function (r) { return r.json(); })
        .then(function (newPlans) {
          if (seq !== loadSeq) return;
          plans = newPlans.map(function (p) {
            if (p.start_date) {
              p.start_date = new Date(p.start_date);
            }
            p.created_at = new Date(p.created_at);
            p.target_date = new Date(p.target_date);
            return p;
          });
          planEls.forEach(function (item) { item.el.remove(); });
          planEls = [];
          renderPlans();
          updatePlanPositions();
        });
    }

    function ensureDateVisible(date) {
      if (date < startDate) {
        extendLeft(dayDiff(startDate, date));
      } else if (date > endDate) {
        extendRight(dayDiff(date, endDate));
      }
    }

    function scrollToDate(date) {
      ensureDateVisible(date);
      var offset = dayDiff(date, startDate) * dayWidth - container.clientWidth / 2 + dayWidth / 2;
      container.scrollLeft = offset;
      updatePlanPositions();
    }

    var todayBtn = document.getElementById('timeline-today-btn');
    if (todayBtn) {
      todayBtn.addEventListener('click', function () { scrollToDate(new Date()); });
    }

    // Re-fetch the currently centered window, bypassing the lastLoadedDate guard
    // (used when toggling a chip changes WHAT we request for the same date).
    function reloadCurrentView() {
      var centerOffset = container.scrollLeft + container.clientWidth / 2;
      var daysFromStart = centerOffset / dayWidth;
      var centerDate = new Date(startDate.getTime() + Math.round(daysFromStart) * 86400000);
      container.dataset.lastLoadedDate = '';
      loadPlans(centerDate);
    }

    var registrationsChip = document.getElementById('chip-registrations');
    if (registrationsChip) {
      registrationsChip.addEventListener('click', function () {
        registrationsEnabled = !registrationsEnabled;
        container.dataset.registrations = registrationsEnabled ? 'true' : 'false';
        registrationsChip.classList.toggle('timeline-chip--active', registrationsEnabled);
        registrationsChip.setAttribute('aria-pressed', registrationsEnabled ? 'true' : 'false');
        reloadCurrentView();
      });
    }

    var modificationsChip = document.getElementById('chip-modifications');
    if (modificationsChip) {
      modificationsChip.addEventListener('click', function () {
        modificationsEnabled = !modificationsEnabled;
        container.dataset.modifications = modificationsEnabled ? 'true' : 'false';
        modificationsChip.classList.toggle('timeline-chip--active', modificationsEnabled);
        modificationsChip.setAttribute('aria-pressed', modificationsEnabled ? 'true' : 'false');
        reloadCurrentView();
      });
    }

    scrollToDate(new Date());

    var scrollTimer;
    container.addEventListener('scroll', function () {
      if (container.scrollLeft < 50) {
        extendLeft(30);
      }
      if (container.scrollLeft + container.clientWidth > scroll.scrollWidth - 50) {
        extendRight(30);
      }
      updatePlanPositions();
      clearTimeout(scrollTimer);
      scrollTimer = setTimeout(function () {
        var centerOffset = container.scrollLeft + container.clientWidth / 2;
        var daysFromStart = centerOffset / dayWidth;
        var centerDate = new Date(startDate.getTime() + Math.round(daysFromStart) * 86400000);
        loadPlans(centerDate);
      }, 200);
    });

    // Listen for plan creation from delegated handler
    const onPlanCreated = function (e) {
      // While a chip is active, the planned creative's derived
      // registration/modification marker stops being eligible (plan anchors
      // are excluded server-side), so re-fetch the authoritative view to drop
      // the now-stale marker. Appending alone would leave it as a duplicate.
      if (registrationsEnabled || modificationsEnabled) {
        reloadCurrentView();
      } else {
        addPlan(e.detail);
      }
    };
    document.addEventListener('plan:created', onPlanCreated);


    // Creative selector input handler - reuse link-creative-modal
    const planSelectCreativeInput = document.getElementById('plan-select-creative-input');
    if (planSelectCreativeInput) {
      const handleInput = function (e) {
        const modal = document.getElementById('link-creative-modal');
        if (!modal) return;

        // Get the controller from the application
        const application = window.Stimulus;
        if (!application) return;

        const controller = application.getControllerForElementAndIdentifier(modal, 'link-creative');
        if (controller) {
          // Open popup if not already open or just update search
          controller.open(planSelectCreativeInput.getBoundingClientRect(), function (item) {
            // Set the creative_id in the hidden field
            const creativeIdField = document.getElementById('plan-creative-id');
            creativeIdField.value = item.id;
            // Trigger change event manually for listeners
            creativeIdField.dispatchEvent(new Event('change'));

            // Manually check validity if the function exists
            if (typeof checkFormValidity === 'function') checkFormValidity();

            // Display the selected creative name
            const label = item.label || item.description || 'Creative #' + item.id;
            // Decode HTML entities for display in input
            const txt = document.createElement("textarea");
            txt.innerHTML = label;
            planSelectCreativeInput.value = txt.value;

            // Trigger validation
            checkFormValidity();
          }, function () {
            // Optional: handle close
          });

          // Sync input value to popup search
          const popupInput = document.getElementById('link-creative-search');
          if (popupInput) {
            popupInput.value = planSelectCreativeInput.value;
            popupInput.dispatchEvent(new Event('input', { bubbles: true }));
            // Maintain focus on our input
            planSelectCreativeInput.focus();
          }
        }
      };

      planSelectCreativeInput.addEventListener('input', handleInput);
      planSelectCreativeInput.addEventListener('click', handleInput);
      planSelectCreativeInput.addEventListener('focus', handleInput);
    }

    // Form validation elements
    const planCreativeIdInput = document.getElementById('plan-creative-id');
    const planTargetDateInput = document.getElementById('plan-target-date');
    const addPlanBtn = document.getElementById('add-plan-btn');

    function checkFormValidity() {
      if (!addPlanBtn) return;

      const creativeId = planCreativeIdInput ? planCreativeIdInput.value : '';
      const targetDate = planTargetDateInput ? planTargetDateInput.value : '';

      if (creativeId && targetDate) {
        addPlanBtn.disabled = false;
      } else {
        addPlanBtn.disabled = true;
      }
    }

    if (planCreativeIdInput && planTargetDateInput && addPlanBtn) {
      // Check on date change
      planTargetDateInput.addEventListener('input', checkFormValidity);
      planTargetDateInput.addEventListener('change', checkFormValidity);

      // Check on creative selection (observer for hidden field)
      const observer = new MutationObserver(checkFormValidity);
      observer.observe(planCreativeIdInput, { attributes: true, attributeFilter: ['value'] });

      // Initial check
      checkFormValidity();
    }
  }

  window.initPlansTimeline = initPlansTimeline;


  // Plan form submission handler using delegation at document level
  // This runs once when module is evaluated
  document.addEventListener('submit', function (e) {
    if (e.target && e.target.id === 'new-plan-form') {
      e.preventDefault();
      const planForm = e.target;

      try {
        const fd = new FormData(planForm);
        const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;

        fetch(planForm.action, {
          method: planForm.method,
          body: fd,
          headers: {
            'Accept': 'application/json',
            'X-CSRF-Token': csrfToken
          }
        }).then(function (r) {
          if (r.ok) return r.json();
          return r.json().then(function (j) { throw j; });
        }).then(function (plan) {
          // Add to local plans if available via closure or re-fetch
          if (plan.start_date) {
            plan.start_date = new Date(plan.start_date);
          }
          plan.created_at = new Date(plan.created_at);
          plan.target_date = new Date(plan.target_date);

          // Find the timeline instance to update
          const timeline = document.getElementById('plans-timeline');
          if (timeline && window.initPlansTimeline) {
            const event = new CustomEvent('plan:created', { detail: plan });
            document.dispatchEvent(event);
          }

          planForm.reset();
          // Clear creative selection
          const creativeIdInput = document.getElementById('plan-creative-id');
          if (creativeIdInput) creativeIdInput.value = '';
          const creativeInput = document.getElementById('plan-select-creative-input');
          if (creativeInput) creativeInput.value = '';

          // Disable button again
          const addPlanBtn = document.getElementById('add-plan-btn');
          if (addPlanBtn) addPlanBtn.disabled = true;
        }).catch(function (err) {
          if (err && err.errors) {
            alertDialog(err.errors.join(', '));
          } else {
            console.error(err);
          }
        });
      } catch (e) {
        console.error(e);
      }
    }
  });
}
