import { contextBadge, contextRemoval, hasRules, removeLabel } from '../../lib/context_chip'

export const SELF_CONTEXT_ID = 'self'

export function contextListItems(context) {
	const items = [{
		id: SELF_CONTEXT_ID,
		creativeId: context.creativeId,
		openCreativeLabel: context.element.dataset.contextOpenCreativeText,
		label: context.currentCreativeSnippet || 'Self',
		iconKey: 'pin',
		muted: context.selfContextDisabled,
		selected: !context.selfContextDisabled,
		actionable: context.canManage,
		statusLabel: context.selfContextDisabled ? context.disabledContextLabel : context.enabledContextLabel
	}]

	context.contexts.forEach(ctx => {
		// Same rule as the chip's remove button in the context bar.
		const removal = contextRemoval(ctx, context.canManage && !ctx.inherited && !ctx.system)
		items.push({
			id: ctx.id,
			creativeId: ctx.id,
			openCreativeLabel: context.element.dataset.contextOpenCreativeText,
			label: ctx.description,
			iconKey: hasRules(ctx) ? 'rule' : 'context',
			muted: Boolean(ctx.disabled),
			selected: !ctx.disabled,
			actionable: context.canManage,
			statusLabel: ctx.disabled ? context.disabledContextLabel : context.enabledContextLabel,
			badge: contextBadge(ctx, context.listTarget.dataset),
			systemRemoval: removal === 'system',
			removeLabel: removeLabel(removal, context.listTarget.dataset)
		})
	})

	return items
}
