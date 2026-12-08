// Collavre Engine - Main Entry Point
// This file imports all Collavre modules and exports the controller registration function

// Import side-effect modules
import "./modules/creatives"
import "./modules/creative_row_swipe"
import "./modules/mention_menu"
import "./modules/command_menu"
import "./modules/modal_dialog"
import "./modules/export_to_markdown"
import "./modules/inbox_panel"
import "./modules/creative_row_editor"
import "./modules/slide_view"

// Import components
import "./components/creative_tree_row"

// Import and re-export lib utilities
import "./lib/apply_lexical_styles"
import "./lib/ppt_formatting"
import "./lib/creative_link_prefetch"
import "./lib/turbo_stream_actions"
import "./lib/turbo_confirm"
import "./lib/utils/creative_link_navigation"
import "./lib/workspace_scroll_restoration"
import { installQuoteSourceHighlight } from "./lib/quote_source_highlight"
import { installSlideChatBridge } from "./lib/slide_chat_bridge"

installQuoteSourceHighlight()
installSlideChatBridge()

// Export controller registration
export { registerControllers } from "./controllers"
