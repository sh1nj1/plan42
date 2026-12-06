function avatarElement(user, size, classes) {
  const wrapper = document.createElement('span')
  wrapper.className = 'avatar-wrapper'
  wrapper.style.width = `${size}px`
  wrapper.style.height = `${size}px`

  const image = document.createElement('img')
  image.src = user.avatar_url
  image.alt = ''
  image.width = size
  image.height = size
  image.className = classes
  image.title = user.name
  image.dataset.userId = user.id
  image.dataset.userName = user.name
  if (user.email) image.dataset.email = user.email
  wrapper.appendChild(image)

  if (user.default_avatar) {
    const initial = document.createElement('span')
    initial.className = 'avatar-initial'
    initial.style.fontSize = `${Math.round(size / 2)}px`
    initial.textContent = user.initial
    wrapper.appendChild(initial)
  }

  return wrapper
}

function quotaStatusLabel(quota, labels) {
  if (quota.exhausted) return labels.quotaUnscheduled

  const retryAt = new Date(quota.retry_at)
  if (retryAt.getTime() > Date.now()) {
    const time = new Intl.DateTimeFormat(undefined, {
      hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
    }).format(retryAt)
    return labels.quotaReturn.replace('%{time}', time)
  }
  return labels.quotaChecking
}

export function healthStateFor(user, presentIds, labels) {
  if (!user) return { online: false, kind: 'offline', label: labels.offline }

  if (user.ai_user && user.agent_quota) {
    return { online: false, kind: 'offline', label: quotaStatusLabel(user.agent_quota, labels) }
  }

  const present = (presentIds || []).some((id) => String(id) === String(user.id))
  if (present || user.agent_online === true) {
    return { online: true, kind: 'online', label: labels.online }
  }
  if (!user.ai_user) return { online: false, kind: 'offline', label: labels.offline }

  const kind = ['offline', 'unknown', 'check_error'].includes(user.agent_health_status)
    ? user.agent_health_status
    : 'unknown'
  return { online: false, kind, label: labels[kind] }
}

export function healthStateForUserId(users, userId, presentIds, labels) {
  const user = (users || []).find((entry) => String(entry.id) === String(userId))
  if (user) return healthStateFor(user, presentIds, labels)

  const online = (presentIds || []).some((id) => String(id) === String(userId))
  return { online, kind: online ? 'online' : 'offline', label: online ? labels.online : labels.offline }
}

function menuHeader(user, state, labels) {
  const header = document.createElement('div')
  header.className = 'comment-user-popup-header'
  header.appendChild(avatarElement(user, 36, 'avatar'))

  const identity = document.createElement('div')
  identity.className = 'comment-user-popup-identity'

  const name = document.createElement('strong')
  name.textContent = user.name
  identity.appendChild(name)

  const email = document.createElement('span')
  email.className = 'comment-user-popup-email'
  email.textContent = user.email || ''
  identity.appendChild(email)

  const status = document.createElement('span')
  status.className = `comment-user-popup-status is-${state.kind}`
  status.dataset.commentUserMenuTarget = 'status'
  status.dataset.onlineText = labels.online
  status.dataset.offlineText = labels.offline

  const dot = document.createElement('span')
  dot.className = 'comment-user-popup-status-dot'
  dot.setAttribute('aria-hidden', 'true')
  status.appendChild(dot)

  const statusLabel = document.createElement('span')
  statusLabel.dataset.commentUserMenuTarget = 'statusLabel'
  statusLabel.textContent = state.label
  status.appendChild(statusLabel)
  identity.appendChild(status)
  header.appendChild(identity)

  return header
}

function menuState(online, healthStatus, statusText, labels) {
  return {
    online,
    kind: healthStatus || (online ? 'online' : 'offline'),
    label: statusText || (online ? labels.online : labels.offline),
  }
}

function enableAgentModel(root, user) {
  if (user.ai_user) {
    root.dataset.controller += ' comment-agent-model'
    root.dataset.commentAgentModelUrlValue = `${user.profile_url}/agent-model`
  }
}

function appendPrimaryAgentButton(menu, user, labels) {
  if (!user.ai_user) return
  const button = document.createElement('button')
  button.type = 'button'
  button.className = 'popup-menu-item'
  button.setAttribute('role', 'menuitem')
  button.dataset.commentUserMenuTarget = 'primaryAgent'
  button.dataset.action = 'click->comment-user-menu#setPrimaryAgent'
  button.dataset.setText = labels.setPrimaryAgent
  button.dataset.clearText = labels.clearPrimaryAgent
  button.textContent = labels.setPrimaryAgent
  button.disabled = true
  menu.appendChild(button)
}

function menuTrigger(user, online, labels, draggable) {
  const trigger = document.createElement('button')
  trigger.type = 'button'
  trigger.className = 'popup-menu-toggle comment-user-menu-trigger'
  trigger.dataset.popupMenuTarget = 'button'
  trigger.dataset.action = 'click->comment-user-menu#syncPrimaryAgent click->popup-menu#toggle' + (user.ai_user ? ' click->comment-agent-model#load' : '')
  trigger.setAttribute('aria-label', labels.open.replace('%{name}', user.name))
  trigger.setAttribute('aria-haspopup', 'menu')
  trigger.setAttribute('aria-expanded', 'false')
  trigger.appendChild(avatarElement(user, 20, `avatar comment-presence-avatar${online ? '' : ' inactive'}`))
  if (draggable) {
    const handle = document.createElement('span')
    handle.className = 'ai-agent-draggable'
    handle.draggable = true
    handle.dataset.agentId = user.id
    handle.appendChild(trigger)
    return handle
  }
  return trigger
}

export function createUserMenu({ user, online, healthStatus, statusText, labels, menuId, draggable = false }) {
  const state = menuState(online, healthStatus, statusText, labels)
  const root = document.createElement('div')
  root.className = 'popup-menu-wrapper comment-user-menu'
  root.dataset.controller = 'popup-menu comment-user-menu'
  enableAgentModel(root, user)
  root.dataset.action = 'popup-menu:open->comment-user-menu#refreshAgentPresence'
  root.dataset.commentUserMenuUserIdValue = user.id
  root.dataset.commentUserMenuUserNameValue = user.name

  root.appendChild(menuTrigger(user, online, labels, draggable))

  const menu = document.createElement('div')
  menu.id = menuId
  menu.className = 'popup-menu comment-user-popup'
  menu.dataset.popupMenuTarget = 'menu'
  menu.dataset.action = 'click->popup-menu#menuClick'
  menu.setAttribute('role', 'menu')
  menu.addEventListener('dragstart', (event) => event.preventDefault())
  // Keep the chat wheel handler from treating the profile as part of the message area.
  menu.addEventListener('wheel', (event) => event.stopPropagation(), { passive: true })
  menu.appendChild(menuHeader(user, state, labels))

  const profile = document.createElement('a')
  profile.href = user.profile_url
  profile.className = 'popup-menu-item'
  profile.dataset.action = 'click->comment-user-menu#visitProfile'
  profile.setAttribute('role', 'menuitem')
  profile.textContent = labels.viewProfile
  menu.appendChild(profile)

  const mention = document.createElement('button')
  mention.type = 'button'
  mention.className = 'popup-menu-item'
  mention.dataset.action = 'click->comment-user-menu#mention'
  mention.setAttribute('role', 'menuitem')
  mention.textContent = labels.mention
  menu.appendChild(mention)
  appendPrimaryAgentButton(menu, user, labels)

  if (draggable) {
    const guide = document.createElement('p')
    guide.className = 'comment-user-popup-guide'
    guide.textContent = labels.dragGuide
    menu.appendChild(guide)
  }

  root.appendChild(menu)
  return root
}

export function userMenuLabels(element) {
  return {
    open: element.dataset.userMenuOpenText || 'Open %{name}\'s profile menu',
    viewProfile: element.dataset.userMenuViewProfileText || 'View profile',
    mention: element.dataset.userMenuMentionText || 'Mention',
    setPrimaryAgent: element.dataset.userMenuSetPrimaryAgentText,
    clearPrimaryAgent: element.dataset.userMenuClearPrimaryAgentText,
    dragGuide: element.dataset.userMenuAgentDragGuideText || '',
    online: element.dataset.participantOnlineText || 'Online',
    offline: element.dataset.participantOfflineText || 'Offline',
    quotaReturn: element.dataset.participantQuotaReturnText,
    quotaChecking: element.dataset.participantQuotaCheckingText,
    quotaUnscheduled: element.dataset.participantQuotaUnscheduledText,
    unknown: element.dataset.participantHealthUnknownText || 'Health status unavailable',
    check_error: element.dataset.participantHealthCheckErrorText || 'Health check error'
  }
}
