import { invalidateCreativeTree } from '../../../lib/creative_tree_invalidation'

export function handleTopicNotification(controller, data) {
    if (data.action === "cron_changed" || data.cron_changed) {
        invalidateCreativeTree()
        controller.loadTopics()
        return true
    }

    if (data.action === "token_usage_changed") {
        controller.dispatch("token-usage-changed", { detail: { topicId: data.topic_id } })
        return true
    }

    return false
}
