import DocumentPreviewController from "./document_preview_controller"
import InlineCreativePickerController from './inline_creative_picker_controller'
import CreativeMoveController from "./creative_move_controller"

// Collavre Engine Controllers
// Import all controllers
import AgentTriggerController from "./agent_trigger_controller"
import PopupMenuController from "./popup_menu_controller"
import ProgressFilterController from "./progress_filter_controller"
import CreativesImportController from "./creatives/import_controller"
import CreativesSelectModeController from "./creatives/select_mode_controller"
import CreativesDragDropController from "./creatives/drag_drop_controller"
import CreativesExpansionController from "./creatives/expansion_controller"
import CreativesDocumentViewController from "./creatives/document_view_controller"
import CreativesDocumentSelectionController from "./creatives/document_selection_controller"
import CreativesRowEditorController from "./creatives/row_editor_controller"
import CreativesTreeController from "./creatives/tree_controller"
import CreativesSyncController from "./creatives/sync_controller"
import CreativesWriteAccessRequestController from "./creatives/write_access_request_controller"
import CommentsLoadingController from "./comments/loading_controller"
import CommentsListController from "./comments/list_controller"
import CommentsFormController from "./comments/form_controller"
import CommentsCreativeQuoteReviewController from "./comments/creative_quote_review_controller"
import CommentsRunOptionsController from "./comments/run_options_controller"
import CommentsPresenceController from "./comments/presence_controller"
import CommentsMentionMenuController from "./comments/mention_menu_controller"
import CommentsTopicsController from "./comments/topics_controller"
import CommentsContextsController from "./comments/contexts_controller"
import CommentsLoopStatusController from "./comments/loop_status_controller"
import CommentsLoopRunChipController from "./comments/loop_run_chip_controller"
import CommentsFeatureCardsController from "./comments/feature_cards_controller"
import CommentsPlaceholderController from "./comments/placeholder_controller"
import CommentsPopupHeightController from "./comments/popup_height_controller"
import CommentsPopupController from "./comments/popup_controller"
import ClickTargetController from "./click_target_controller"
import CopyLinkController from "./copy_link_controller"
import TabsController from "./tabs_controller"
import ToolCategoryController from "./tool_category_controller"
import LinkCreativeController from "./link_creative_controller"
import TopicSearchController from "./topic_search_controller"
import TopicListController from "./topic_list_controller"
import EntityListController from "./entity_list_controller"
import CommonPopupController from "./common_popup_controller"
import CommentController from "./comment_controller"
import CommentAgentModelController from "./comment_agent_model_controller"
import CommentUserMenuController from "./comment_user_menu_controller"
import ReactionPickerController from "./reaction_picker_controller"
import ShareInviteController from "./share_invite_controller"
import ShareUserSearchController from "./share_user_search_controller"
import CommentVersionController from "./comment_version_controller"
import InlineThreadsController from "./inline_threads_controller"
import OrgChartController from "./org_chart_controller"
import CommentBadgeController from "./comment_badge_controller"
import ShareModalController from "./share_modal_controller"
import CommentImageLightboxController from "./comment_image_lightbox_controller"
import CreativeImageLightboxController from "./creative_image_lightbox_controller"
import ImageLightboxController from "./image_lightbox_controller"
import SearchPopupController from "./search_popup_controller"
import LandingVideoController from "./landing_video_controller"
import InboxBadgeController from "./inbox_badge_controller"
import NoticeBarController from "./notice_bar_controller"
import LastVisitedCreativeController from "./last_visited_creative_controller"
import WorkspaceTreeController from "./workspace_tree_controller"
import GatewayBeaconController from "./gateway_beacon_controller"
import GatewayCheckController from "./gateway_check_controller"
import AgentConnectionController from "./agent_connection_controller"
import AgentVendorController from "./agent_vendor_controller"
import DesktopProxySetupController from "./desktop_proxy_setup_controller"
import CreativeHistoryDetailController from "./creative_history_detail_controller"
import CreativeHistoryController from "./creative_history_controller"
import CreativeHistoryUndoController from "./creative_history_undo_controller"
import CronBadgeController from "./cron_badge_controller"

// Export all controllers
export {
  InlineCreativePickerController,
  CreativeMoveController,
  AgentTriggerController,
  PopupMenuController,
  ProgressFilterController,
  CreativesImportController,
  CreativesSelectModeController,
  CreativesDragDropController,
  CreativesExpansionController,
  CreativesDocumentViewController,
  CreativesDocumentSelectionController,
  CreativesRowEditorController,
  CreativesTreeController,
  CreativesSyncController,
  CommentsLoadingController,
  CommentsListController,
  CommentsFormController,
  CommentsCreativeQuoteReviewController,
  CommentsPresenceController,
  CommentsMentionMenuController,
  CommentsTopicsController,
  CommentsLoopStatusController,
  CommentsPopupController,
  ClickTargetController,
  CopyLinkController,
  TabsController,
  ToolCategoryController,
  LinkCreativeController,
  TopicSearchController,
  TopicListController,
  EntityListController,
  CommonPopupController,
  CommentController,
  CommentUserMenuController,
  ReactionPickerController,
  ShareInviteController,
  ShareUserSearchController,
  CommentVersionController,
  InlineThreadsController,
  OrgChartController,
  ShareModalController,
  ImageLightboxController,
  CreativeImageLightboxController,
  SearchPopupController,
  CommentBadgeController,
  LandingVideoController,
  InboxBadgeController,
  NoticeBarController,
  LastVisitedCreativeController,
  WorkspaceTreeController,
  GatewayCheckController,
  AgentConnectionController,
  AgentVendorController,
  DesktopProxySetupController,
  CreativeHistoryDetailController,
  CreativeHistoryController,
  CreativeHistoryUndoController,
  CronBadgeController
}

function registerImageLightboxControllers(application) {
  application.register("image-lightbox", ImageLightboxController)
  application.register("comment-image-lightbox", CommentImageLightboxController)
  application.register("creative-image-lightbox", CreativeImageLightboxController)
}

// Always-present app chrome: the top notice bar and the inbox badge.
function registerAppChromeControllers(application) {
  application.register("notice-bar", NoticeBarController)
  application.register("inbox-badge", InboxBadgeController)
}

function registerCreativeControllers(application) {
  application.register("document-preview", DocumentPreviewController)
  application.register("creatives--import", CreativesImportController)
  application.register("creatives--select-mode", CreativesSelectModeController)
  application.register("creatives--drag-drop", CreativesDragDropController)
  application.register("creatives--expansion", CreativesExpansionController)
  application.register("creatives--document-view", CreativesDocumentViewController)
  application.register("creatives--document-selection", CreativesDocumentSelectionController)
  application.register("creatives--row-editor", CreativesRowEditorController)
  application.register("creatives--tree", CreativesTreeController)
  application.register("creatives--sync", CreativesSyncController)
  application.register("creatives--write-access-request", CreativesWriteAccessRequestController)
}

// Chat header loop controls: the loop status button and the topic run chip.
function registerLoopControlControllers(application) {
  application.register("comments--loop-status", CommentsLoopStatusController)
  application.register("comments--loop-run-chip", CommentsLoopRunChipController)
}

// Agent new/edit forms and gateway settings.
function registerAgentSettingsControllers(application) {
  application.register("gateway-check", GatewayCheckController)
  application.register("gateway-beacon", GatewayBeaconController)
  application.register("agent-connection", AgentConnectionController)
  application.register("agent-vendor", AgentVendorController)
  application.register("tool-category", ToolCategoryController)
}

// Sharing UI: the share modal, its invite/user search, and copy-link buttons.
function registerShareControllers(application) {
  application.register("share-modal", ShareModalController)
  application.register("share-invite", ShareInviteController)
  application.register("share-user-search", ShareUserSearchController)
  application.register("copy-link", CopyLinkController)
}

// Registration function for use with a Stimulus application
export function registerControllers(application) {
  application.register("creative-move", CreativeMoveController)
  application.register("agent-trigger", AgentTriggerController)
  application.register("popup-menu", PopupMenuController)
  application.register("progress-filter", ProgressFilterController)
  registerCreativeControllers(application)
  application.register("comments--loading", CommentsLoadingController)
  application.register("comments--list", CommentsListController)
  application.register("comments--form", CommentsFormController)
  application.register("comments--creative-quote-review", CommentsCreativeQuoteReviewController)
  application.register("comments--run-options", CommentsRunOptionsController)
  application.register("comments--presence", CommentsPresenceController)
  application.register("comments--mention-menu", CommentsMentionMenuController)
  application.register("comments--topics", CommentsTopicsController)
  application.register("comments--contexts", CommentsContextsController)
  registerLoopControlControllers(application)
  application.register("comments--feature-cards", CommentsFeatureCardsController)
  application.register("comments--placeholder", CommentsPlaceholderController)
  application.register("comments--popup", CommentsPopupController)
  application.register("comments--popup-height", CommentsPopupHeightController)
  application.register("click-target", ClickTargetController)
  application.register("tabs", TabsController)
  application.register("link-creative", LinkCreativeController)
  application.register("inline-creative-picker", InlineCreativePickerController)
  application.register("topic-search", TopicSearchController)
  application.register("topic-list", TopicListController)
  application.register("entity-list", EntityListController)
  application.register("common-popup", CommonPopupController)
  application.register("comment", CommentController)
  application.register("comment-agent-model", CommentAgentModelController)
  application.register("comment-user-menu", CommentUserMenuController)
  application.register("reaction-picker", ReactionPickerController)
  application.register("comment-version", CommentVersionController)
  application.register("inline-threads", InlineThreadsController)
  application.register("org-chart", OrgChartController)
  registerShareControllers(application)
  registerImageLightboxControllers(application)
  application.register("search-popup", SearchPopupController)
  application.register("comment-badge", CommentBadgeController)
  application.register("landing-video", LandingVideoController)
  registerAppChromeControllers(application)
  application.register("last-visited-creative", LastVisitedCreativeController)
  application.register("workspace-tree", WorkspaceTreeController)
  registerAgentSettingsControllers(application)
  application.register("desktop-proxy-setup", DesktopProxySetupController)
  application.register("creative-history-detail", CreativeHistoryDetailController)
  application.register("creative-history", CreativeHistoryController)
  application.register("creative-history-undo", CreativeHistoryUndoController)
  application.register("cron-badge", CronBadgeController)
}
