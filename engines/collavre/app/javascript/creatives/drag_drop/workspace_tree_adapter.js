import { createDragDropRegistry } from '../../lib/dnd/registry'
import { getDragKind, readDragData, writeDragData } from '../../lib/dnd/envelope'
import {
  dispatchDropCompletion,
  emitDropSignal,
  ensureDragWindowId,
} from '../../lib/dnd/session'
import { getVerticalDropPosition } from '../../lib/dnd/hit_test'
import { initIndicator, showLinkHover, hideLinkHover } from './indicator'
import { reportPartialMove } from './move_feedback'
import { executeMoveCommand } from './move_command'
import { renderCommittedMove } from './operations'
import {
  hasKnownWorkspaceCycle,
  showWorkspaceDropPreview,
  workspaceItemFromRow,
} from './workspace_tree_dom'

export const WORKSPACE_TREE_EXPAND_DELAY_MS = 600
const ROW_SELECTOR = '.creative-workspace-tree-row[data-creative-id]'

function creativePayload(item, row) {
  const creativeId = item.dataset.creativeId
  const parentId = item.dataset.parentId || null
  return {
    creativeId,
    treeId: row.id,
    parentId,
    level: Number(item.dataset.level || 1),
    isRoot: !parentId,
    source: 'workspace-tree',
    sourceWindowId: ensureDragWindowId(),
  }
}

function startWorkspaceDrag({ el: row, event, setLocalData }) {
  const item = workspaceItemFromRow(row)
  if (!item || !event.dataTransfer) return false

  const payload = creativePayload(item, row)
  const data = {
    kind: 'creative',
    ids: [payload.creativeId],
    payload,
  }
  if (!writeDragData(event.dataTransfer, data)) setLocalData(data)
  event.dataTransfer.effectAllowed = 'copyMove'
  row.classList.add('is-dragging')
}

function endWorkspaceDrag({ el: row }) {
  row.classList.remove('is-dragging')
}

function hitWorkspaceRow({ el: row, event, previousHit }) {
  return getVerticalDropPosition({
    clientY: event.clientY,
    rect: row.getBoundingClientRect(),
    previousPosition: previousHit,
  })
}

function previewWorkspaceRow(controller, expandDelay, { el: row, hit, event }) {
  const item = workspaceItemFromRow(row)
  const clearHighlight = showWorkspaceDropPreview(row, hit)
  workspaceDropEffect({ event })
  let expandTimer = null
  if (hit === 'child' && item?.dataset.hasChildren === 'true' && item.dataset.expanded !== 'true') {
    expandTimer = window.setTimeout(() => {
      expandTimer = null
      controller.expandBranchForDrag(item.dataset.creativeId)
    }, expandDelay)
  }

  return () => {
    if (expandTimer) window.clearTimeout(expandTimer)
    controller.cancelDragExpansion?.()
    clearHighlight()
    hideLinkHover()
  }
}

function completionDetail(ids, payload, targetId, direction) {
  const sourceSucceeded = ids.includes(String(payload.creativeId))
  return {
    creativeId: sourceSucceeded ? String(payload.creativeId) : ids[0],
    creativeIds: ids,
    // The originating tree belongs to the dragged row, not the first bundle ID.
    treeId: sourceSucceeded ? payload.treeId : null,
    sourceWindowId: payload.sourceWindowId || null,
    targetCreativeId: targetId,
    direction,
    context: 'target',
  }
}

function notifyMoveCompletion(ids, payload, targetId, direction, mode) {
  const detail = completionDetail(ids, payload, targetId, direction)
  const rendered = mode === 'move' && ids.length === 1 && renderCommittedMove(ids[0], targetId, direction)
  dispatchDropCompletion({ ...detail, rendered })
  if (mode === 'move' && detail.sourceWindowId) emitDropSignal(detail)
}

async function performWorkspaceDrop({ root, execute, partialFailureMessage, el: row, event, hit, ids, payload }) {
  const targetItem = workspaceItemFromRow(row)
  if (!targetItem || hasKnownWorkspaceCycle({ root, ids, targetItem, direction: hit })) return

  const mode = event.shiftKey ? 'link' : 'move'

  let result
  try {
    result = await execute({ ids, targetId: targetItem.dataset.creativeId, direction: hit, mode })
  } catch (error) {
    console.error('Failed to execute workspace tree drop', error)
    return
  }

  reportPartialMove(result, partialFailureMessage)

  // A failure and a partial success differ only in how many ids landed, and
  // nothing landing is the one case with nobody to notify.
  if (result.succeededIds.length === 0) return

  notifyMoveCompletion(result.succeededIds, payload, targetItem.dataset.creativeId, hit, mode)
}

function workspaceDropEffect({ event }) {
  if (event.shiftKey) showLinkHover(event.clientX, event.clientY)
  else hideLinkHover()
  return event.shiftKey ? 'copy' : 'move'
}

export function createWorkspaceTreeDragDrop({
  root = document,
  controller,
  execute = executeMoveCommand,
  expandDelay = WORKSPACE_TREE_EXPAND_DELAY_MS,
  partialFailureMessage = '',
} = {}) {
  initIndicator()
  const registry = createDragDropRegistry({
    root,
    getKind: getDragKind,
    readData: readDragData,
    onError: (error) => console.error('Workspace tree drag and drop failed', error),
  })

  registry.registerDragSource({
    selector: ROW_SELECTOR,
    onDragStart: startWorkspaceDrag,
    onDragEnd: endWorkspaceDrag,
  })
  registry.registerDropZone({
    selector: ROW_SELECTOR,
    accepts: 'creative',
    hitTest: hitWorkspaceRow,
    preview: (details) => previewWorkspaceRow(controller, expandDelay, details),
    onDrop: (details) => performWorkspaceDrop({ root, execute, partialFailureMessage, ...details }),
    dropEffect: workspaceDropEffect,
  })

  return registry
}
