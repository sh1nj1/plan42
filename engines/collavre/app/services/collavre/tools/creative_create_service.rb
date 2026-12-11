module Collavre
require "sorbet-runtime"
require "rails_mcp_engine"
module Tools
  class CreativeCreateService
    extend T::Sig
    extend ToolMeta
    include CreativeTypeFields
    include CreativeBlockSplit

    tool_name "creative_create_service"
    tool_description "Create a new Creative (task/content block) in the hierarchical structure. Creatives function like tasks in a tree structure, with automatic progress calculation.\n\nUse this to:\n- Create new tasks under a parent Creative\n- Add sub-items to organize work\n- Build hierarchical project structures\n\nMatch the shape of the siblings: where they are one-line titles, write a one-line title. Content longer than one block is split into a title and child Creatives (see the description parameter).\n\nNote: The description field is written as Markdown. It may also be raw `.ppt-slide` HTML for a slide layout (see the description parameter). A parent with inherited ai_write_policy=review stores a draft in History for approval. To create a Ruby MCP tool, put a fenced ruby code block using the rails_mcp_engine ToolMeta DSL in description. Saving only requests owner approval; discover and run the approved tool with meta_tool.\n\nTo create an automation rule, pass creative_type: \"workflow_rule\" and rule settings under a document (Automation, a workflow stage, ...). Rules cannot be created where ai_write_policy=review applies."

    tool_param :description, description: "The content/title of the Creative, written in Markdown (GitHub-Flavored: headings, bold/italic, lists, links, tables, code blocks, task lists). A single newline is a line break. Plain text is stored as-is. Example: 'Short one-line title'. #{BLOCK_GUIDE} #{SlideHtmlGuide::DESCRIPTION}", required: true
    tool_param :parent_id, description: "ID of the parent Creative. Required to create under a specific parent. If omitted, creates a root Creative.", required: false
    tool_param :progress, description: "Initial progress value (0.0 to 1.0). Default is 0.", required: false
    tool_param :after_id, description: "ID of a sibling Creative to insert after. Used for ordering.", required: false
    tool_param :before_id, description: "ID of a sibling Creative to insert before. Used for ordering.", required: false
    tool_param :creative_type, description: TYPE_PARAM_DESCRIPTION, required: false
    tool_param :rule, description: RULE_PARAM_DESCRIPTION, required: false

    sig do
      params(
        description: String, parent_id: T.nilable(Integer), progress: T.nilable(Numeric),
        after_id: T.nilable(Integer), before_id: T.nilable(Integer),
        creative_type: T.nilable(String), rule: T.nilable(T::Hash[String, T.untyped])
      ).returns(T::Hash[Symbol, T.untyped])
    end
    def call(description:, parent_id: nil, progress: nil, after_id: nil, before_id: nil, creative_type: nil, rule: nil)
      raise "Current.user is required" unless Current.user

      if parent_id.blank? && Kollavy::AccessScope.restricted?
        return { error: I18n.t("collavre.kollavy.parent_required") }
      end

      # Validate parent permission if specified
      parent = nil
      if parent_id.present?
        parent = Creative.find_by(id: parent_id)
        unless parent
          return { error: "Parent Creative not found", id: parent_id }
        end
        unless parent.has_permission?(Current.user, :write)
          return { error: "No write permission on parent Creative", id: parent_id }
        end
      end

      targets = review_targets(parent, before_id, after_id)
      return type_review_error(parent_id) if type_change_under_review?(creative_type, rule, targets)

      shape, title_error = block_split_plan(description, whole: rule_input?(creative_type, rule), id: parent_id)
      return title_error if title_error

      Creatives::AiWritePolicy.capture(creatives: targets, anchor: parent) do
        create_block(
          shape, description: description, parent: parent, progress: progress,
          after_id: after_id, before_id: before_id, creative_type: creative_type, rule: rule
        )
      end
    end

    private

    # Creates the Creative and, when the content is longer than one block,
    # files everything after its title line under it.
    def create_block(shape, description:, **attributes)
      Creative.transaction(requires_new: true) do
        result = perform_create(description: shape ? shape.title_with_references : description, **attributes)
        next result unless shape && result[:success]

        result.merge(file_block_body(shape, under: Creative.find(result[:id])))
      end
    rescue ActiveRecord::RecordInvalid => error
      { error: block_split_message(:child_save_failed), details: error.record.errors.full_messages, id: attributes[:parent]&.id }
    end

    # A workflow rule cannot have children, so its body is never split.
    def rule_input?(creative_type, rule)
      !rule.nil? || (creative_type.is_a?(String) && creative_type.valid_encoding? &&
        Creatives::TypeTransition.normalize(creative_type) == RULE_TYPE)
    end

    def review_targets(parent, before_id, after_id)
      targets = [ parent, parent&.effective_origin ]
      targets.concat(Creatives::ProgressPropagationTargets.new(parent.effective_origin).call) if parent
      return targets unless before_id.present? || after_id.present?

      targets.concat(parent ? parent.children.to_a : Creative.roots.to_a)
    end

    def perform_create(description:, parent:, progress:, after_id:, before_id:, creative_type:, rule:)
      # Build the creative. The description is authored as Markdown: store it as
      # the canonical markdown_source and let Describable#convert_markdown_to_html
      # render it to the HTML description (markdown_editor defaults to the
      # advanced "source" surface for tool/MCP writes).
      creative = Creative.new(
        parent: parent,
        progress: progress || 0
      )
      creative.content_type_input = "markdown"
      creative.markdown_source = description

      # Set user based on parent or current user
      creative.user = parent ? parent.user : Current.user
      creative.creative_type = creative_type unless creative_type.nil?

      error = save_with_rule(creative, rule)
      return error if error

      # Handle ordering
      handle_ordering(creative, before_id: before_id, after_id: after_id)

      # Broadcast after ordering so sequence and previous_sibling are correct
      creative.reload
      creative.broadcast_creative_created(after_id: after_id)

      {
        success: true,
        id: creative.id,
        description: creative.description,
        parent_id: creative.parent_id,
        progress: creative.progress,
        **type_result(creative)
      }
    end

    # The type is validated on the first save; rule settings need the saved
    # rule (TypeTransition refuses a non-rule that already carries settings),
    # so both saves share one transaction.
    def save_with_rule(creative, rule)
      error = nil
      Creative.transaction(requires_new: true) do
        unless creative.save
          error = { error: "Failed to create Creative", details: creative.errors.full_messages }
          raise ActiveRecord::Rollback
        end
        error = save_rule(creative, rule, created: true) unless rule.nil?
        raise ActiveRecord::Rollback if error
      end
      error
    end

    def handle_ordering(creative, before_id:, after_id:)
      return unless before_id.present? || after_id.present?

      siblings = creative.parent ? creative.parent.children.order(:sequence).to_a : Creative.roots.order(:sequence).to_a
      siblings.reject! { |s| s.id == creative.id }

      if before_id.present?
        before_creative = Creative.find_by(id: before_id)
        if before_creative && before_creative.parent_id == creative.parent_id
          index = siblings.index { |s| s.id == before_creative.id } || 0
          siblings.insert(index, creative)
        end
      elsif after_id.present?
        after_creative = Creative.find_by(id: after_id)
        if after_creative && after_creative.parent_id == creative.parent_id
          index = siblings.index { |s| s.id == after_creative.id } || -1
          siblings.insert(index + 1, creative)
        end
      end

      resequence(siblings)
    end

    def resequence(siblings)
      Creatives::History.record_bulk(siblings, operation: "reorder") do
        siblings.each_with_index { |creative, index| creative.update_column(:sequence, index) }
      end
    end
  end
end
end
