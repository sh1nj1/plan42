module Collavre
require "sorbet-runtime"
require "rails_mcp_engine"
module Tools
  class CreativeUpdateService
    extend T::Sig
    extend ToolMeta
    include CreativeTypeFields
    include CreativeBlockSplit

    tool_name "creative_update_service"
    tool_description "Update an existing Creative's content, progress, or parent. Use this to:\n- Modify the description/title of a Creative\n- Rewrite a slide layout by passing its whole `.ppt-slide` HTML (see the description parameter)\n- Mark a Creative with no progress-counting children as complete (progress = 1.0)\n- Move a Creative to a different parent\n\nProgress constraints:\n- Only 1.0 (100%) is allowed — partial progress updates are not supported\n- Only Creatives with no progress-counting children can have their progress updated\n- Parent Creative progress is automatically calculated from progress-counting children\n\nA description longer than one block is split: its first line stays as the title and the rest is added under the Creative as children (see the description parameter).\n\nUse creative_retrieval_service to find the correct Creative before updating. A Creative with inherited ai_write_policy=review stores a draft in History for approval. To edit a Ruby MCP tool, replace its code block in description while preserving other content. Source changes require owner approval again; verify availability with meta_tool after approval.\n\nTo turn a Creative into an automation rule or edit an existing rule, pass creative_type: \"workflow_rule\" and/or rule settings. Types and rules cannot be changed where ai_write_policy=review applies."

    tool_param :id, description: "The ID of the Creative to update.", required: true
    tool_param :description, description: "New content/title for the Creative, written in Markdown (GitHub-Flavored: headings, bold/italic, lists, links, tables, code blocks, task lists). A single newline is a line break. Replaces the whole body. If omitted, the description remains unchanged. #{BLOCK_GUIDE} On update the split-off body is added after any existing children, which are kept. #{SlideHtmlGuide::DESCRIPTION}", required: false
    tool_param :progress, description: "Set to 1.0 to mark a leaf Creative as complete. Only 1.0 is allowed; partial progress and updates on parent Creatives are rejected.", required: false
    tool_param :parent_id, description: "New parent Creative ID to move this Creative under. If omitted, nil, or 0, the parent remains unchanged.", required: false
    tool_param :creative_type, description: "#{TYPE_PARAM_DESCRIPTION} If omitted, the type remains unchanged.", required: false
    tool_param :rule, description: "#{RULE_PARAM_DESCRIPTION} If omitted, the rule settings remain unchanged.", required: false

    sig do
      params(
        id: Integer, description: T.nilable(String), progress: T.nilable(Numeric), parent_id: T.nilable(Integer),
        creative_type: T.nilable(String), rule: T.nilable(T::Hash[String, T.untyped])
      ).returns(T::Hash[Symbol, T.untyped])
    end
    def call(id:, description: nil, progress: nil, parent_id: nil, creative_type: nil, rule: nil)
      raise "Current.user is required" unless Current.user

      creative = Creative.find_by(id: id)
      return { error: "Creative not found", id: id } unless creative
      return { error: "No write permission on this Creative", id: id } unless creative.has_permission?(Current.user, :write)

      # Get the effective origin for updating content
      base = creative.effective_origin
      destination = Creative.find_by(id: parent_id) if parent_id.present? && parent_id != 0

      affects_progress = progress.present? || rule_conversion?(creative_type) || reopens_slide?(base, description)
      targets = review_targets(creative, base, destination, affects_progress, parent_id)
      return type_review_error(id) if type_change_under_review?(creative_type, rule, targets)

      shape, title_error = block_split_plan(description, whole: rule_body?(creative, base, creative_type, rule), id: id)
      return title_error if title_error

      Creatives::AiWritePolicy.capture(
        creatives: targets, anchor: Creatives::AiWritePolicy.agent_anchor || creative
      ) do
        with_rule_parent_lock(creative, rule) do
          base.with_lock do
            perform_update(
              creative: creative, base: base, description: description, progress: progress,
              parent_id: parent_id, creative_type: creative_type, rule: rule, shape: shape
            )
          end
        end
      end
    end

    private

    # Lock the parent before the rule, as the rule editor does, so the parent
    # admin check sees a stable placement.
    def with_rule_parent_lock(creative, rule, &block)
      parent = creative.parent
      return yield if rule.nil? || parent.nil?

      parent.with_lock(&block)
    end

    # A workflow rule cannot have children, so its body is never split.
    def rule_body?(creative, base, creative_type, rule)
      !rule.nil? || rule_conversion?(creative_type) || base.workflow_rule? || creative.workflow_rule?
    end

    # A workflow rule is excluded from progress, so converting a leaf
    # recalculates its ancestors just like a progress update does. Compare the
    # normalized spelling TypeTransition will store, so "Workflow_Rule " counts.
    def rule_conversion?(creative_type)
      creative_type.is_a?(String) && creative_type.valid_encoding? &&
        Creatives::TypeTransition.normalize(creative_type) == RULE_TYPE
    end

    # Editing an approved slide's body resets its progress (SlideApproval),
    # which rolls up just like an explicit progress update.
    def reopens_slide?(base, description)
      description.present? && base.slide_review_reopenable?
    end

    def review_targets(creative, base, destination, affects_progress, parent_id)
      targets = [ creative, base, destination ]
      targets.concat(Creatives::ProgressPropagationTargets.new(base).call) if affects_progress
      targets.concat(move_progress_targets(creative, destination)) if parent_id.present? && parent_id != 0
      targets
    end

    def move_progress_targets(creative, destination)
      sources = [ creative.parent, destination ].compact
      [ *sources, *sources.flat_map { |source| Creatives::ProgressPropagationTargets.new(source.effective_origin).call } ]
    end

    def perform_update(creative:, base:, description:, progress:, parent_id:, creative_type:, rule:, shape: nil)
      description_provided = prepare_description(base, shape ? shape.title_with_references : description)
      updates, error = progress_updates(base, progress, creative.id)
      return error if error

      parent_updates, error = parent_updates(creative, parent_id)
      return error if error

      type_provided = prepare_type(creative, base, creative_type)
      result = nil
      Creative.transaction(requires_new: true) do
        result = apply_updates(creative, base, updates, parent_updates, description_provided || type_provided)
        result = save_rule(creative, rule) || success_result(creative, base) if result[:success] && !rule.nil?
        raise ActiveRecord::Rollback if result[:error]

        result = result.merge(file_block_body(shape, under: base)) if shape
      end
      result
    rescue ActiveRecord::RecordInvalid => error
      { error: block_split_message(:child_save_failed), details: error.record.errors.full_messages, id: creative.id }
    end

    # The type lives on the origin; the placement decides where a rule would apply.
    def prepare_type(creative, base, creative_type)
      return false if creative_type.nil?

      base.creative_type_placement = creative
      base.creative_type = creative_type
      true
    end

    def prepare_description(base, description)
      return false unless description.present?

      # Tool-authored GFM is canonical and must reopen in the source editor so
      # structures that the rich editor cannot represent are not rewritten.
      base.content_type_input = "markdown"
      base.markdown_source = description
      base.markdown_editor = "source"
      true
    end

    def progress_updates(base, progress, creative_id)
      return [ {}, nil ] unless progress.present?

      progress_value = progress.to_f.clamp(0.0, 1.0)
      unless progress_value == 1.0
        return [ {}, { error: "Only progress of 1.0 (100%) is allowed. Partial progress updates are not supported.", id: creative_id } ]
      end
      # Rules and attached files are not work, so they do not make a parent.
      if base.children.any?(&:counts_toward_progress?)
        return [ {}, { error: "Cannot update progress on a parent Creative. Only leaf Creatives (with no progress-counting children) can be marked complete.", id: creative_id } ]
      end

      [ { progress: progress_value }, nil ]
    end

    def parent_updates(creative, parent_id)
      return [ {}, nil ] unless parent_id.present? && parent_id != 0
      return [ {}, { error: "Cannot set a Creative as its own parent", id: creative.id } ] if parent_id == creative.id

      new_parent = Creative.find_by(id: parent_id)
      return [ {}, { error: "New parent Creative not found", parent_id: parent_id } ] unless new_parent
      unless new_parent.has_permission?(Current.user, :write)
        return [ {}, { error: "No write permission on new parent Creative", parent_id: parent_id } ]
      end
      if new_parent.self_and_ancestors.include?(creative)
        return [ {}, { error: "Cannot move Creative under its own descendant", parent_id: parent_id } ]
      end

      [ { parent_id: parent_id }, nil ]
    end

    def apply_updates(creative, base, updates, parent_updates, description_provided)
      success = parent_updates.blank? || creative.update(parent_updates)
      if success && (updates.present? || description_provided)
        base.assign_attributes(updates) if updates.present?
        success = base.save
      end

      success ? success_result(creative, base) : failure_result(creative, base)
    end

    def success_result(creative, base)
      creative.reload
      base.reload
      {
        success: true,
        id: creative.id,
        description: base.description,
        parent_id: creative.parent_id,
        progress: base.progress,
        # A link row shows its origin's type unless it carries its own rule.
        **type_result(creative.workflow_rule? ? creative : base)
      }
    end

    def failure_result(creative, base)
      { error: "Failed to update Creative", details: creative.errors.full_messages + base.errors.full_messages }
    end
  end
end
end
