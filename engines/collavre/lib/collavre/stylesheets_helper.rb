require "active_support"

module Collavre
  # Engine stylesheet tags for host layouts.
  #
  # This lives in `lib/` rather than `app/helpers/` so the engine initializer can
  # mix it into `ActionView::Base` at boot: host apps that mount the gem without
  # including `Collavre::ApplicationHelper` still get `collavre_stylesheets` in
  # their own layouts and controller views.
  module StylesheetsHelper
    # All Collavre engine stylesheets in load order.
    # Host apps should call <%= collavre_stylesheets %> in their layout <head>
    # instead of listing individual stylesheet_link_tags.
    COLLAVRE_STYLESHEETS = %w[
      collavre/design_tokens
      collavre/dark_mode
      collavre/secret_fields
      collavre/gnb
      collavre/creatives
      collavre/actiontext
      collavre/attachment_card
      collavre/activity_logs
      collavre/user_menu
      collavre/org_chart
      collavre/popup
      collavre/comments_popup
      collavre/workspace
      collavre/tables
      collavre/code_highlight
      collavre/comment_versions
      collavre/inline_threads
      collavre/mention_menu
      collavre/modal_dialog
      collavre/slide_view
      collavre/image_lightbox
      collavre/search_popup
      collavre/agent_connections
      collavre/agent_gateways
      collavre/notice_bar
      collavre/workflow_rule_panel
    ].freeze

    COLLAVRE_PRINT_STYLESHEETS = %w[
      collavre/print
    ].freeze

    # Stylesheets split into ordered partials. Tags for the group name expand to
    # one tag per partial, in this order, so the cascade matches the original
    # single file and the browser fetches the partials in parallel. Each group
    # also keeps a manifest at its own name that @imports the partials, for
    # hosts that link or @import it directly; keep the two lists in sync.
    COLLAVRE_STYLESHEET_GROUPS = {
      "collavre/comments_popup" => %w[
        collavre/comments_popup/popup_shell
        collavre/comments_popup/messages
        collavre/comments_popup/message_actions
        collavre/comments_popup/composer
        collavre/comments_popup/header_chips
        collavre/comments_popup/topic_chips
        collavre/comments_popup/creative_history
        collavre/comments_popup/topic_list
        collavre/comments_popup/selection_streaming
        collavre/comments_popup/empty_state
        collavre/comments_popup/topic_editors
      ].freeze
    }.freeze

    # Renders all Collavre engine stylesheet tags.
    # Call this once in the host app's layout <head> section.
    #
    #   <%= collavre_stylesheets %>
    #
    def collavre_stylesheets
      tags = COLLAVRE_STYLESHEETS.map do |sheet|
        collavre_stylesheet_link_tag(sheet)
      end
      tags += COLLAVRE_PRINT_STYLESHEETS.map do |sheet|
        collavre_stylesheet_link_tag(sheet, media: "print")
      end
      safe_join(tags, "\n    ")
    end

    # Like `stylesheet_link_tag`, but expands a split stylesheet group into its
    # partials. Use it for Collavre stylesheets in views:
    #
    #   <%= collavre_stylesheet_link_tag "collavre/comments_popup", media: "all" %>
    #
    def collavre_stylesheet_link_tag(sheet, **options)
      sheets = COLLAVRE_STYLESHEET_GROUPS.fetch(sheet, [ sheet ])
      safe_join(sheets.map { |part| stylesheet_link_tag(part, **options) }, "\n    ")
    end
  end
end

# Host apps mount this engine without necessarily including
# `Collavre::ApplicationHelper`, so `collavre_stylesheets` has to reach the host
# view context on its own — otherwise the documented layout call raises
# NoMethodError on host-controller pages and every engine style, including
# drag-and-drop feedback, is missing. The hook is registered here rather than in
# an engine initializer because `collavre/engine.rb` requires this file at load
# time, long before ActionView::Base is defined.
ActiveSupport.on_load(:action_view) do
  include Collavre::StylesheetsHelper
end
