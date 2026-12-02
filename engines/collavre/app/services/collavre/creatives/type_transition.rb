# frozen_string_literal: true

module Collavre
  module Creatives
    class TypeTransition
      MAX_LENGTH = 64

      def initialize(creative, input, user, placement: nil)
        @creative, @input, @user = creative, input, user
        @placement = placement || creative
      end

      def apply
        return error(:invalid) unless valid_input?

        target = @input.unicode_normalize(:nfkc).strip.gsub(/[[:space:]]+/, " ").downcase
        return error(:invalid) if target.length > MAX_LENGTH
        return if target == @creative.creative_type

        rejection = rejection_for(target)
        return error(rejection) if rejection

        @creative.data = (@creative.data || {}).except("kind")
        @creative.data["kind"] = target unless target.empty?
      end

      private

      def rejection_for(target)
        return :protected unless convertible?(target)
        return :data_present if workflow_data?
        return :admin_required unless admin_allowed?(target)
        return :read_only if read_only?

        :incompatible if one_way?(target) && !one_way_compatible?
      end

      def admin_allowed?(target)
        return true unless admin_boundary?(target)

        admin? && (!one_way?(target) || parent_admin?)
      end

      # A protected type is never left; :both types are never entered either.
      def convertible?(target)
        CreativeTypes.protection(@creative.creative_type) == :none && CreativeTypes.protection(target) != :both
      end

      def one_way?(target)
        CreativeTypes.protection(target) == :one_way
      end

      # A one-way type (a workflow rule) is a leaf configured through its own
      # editor: it needs a parent the rule editor and resolver accept (still a
      # workflow until rules may live under any document), no inbox placement,
      # and nothing it would orphan.
      def one_way_compatible?
        parent = @creative.parent&.effective_origin(Set.new)
        return false unless parent&.workflow? && parent.archived_at.nil?

        placement_parent = @placement.parent&.effective_origin(Set.new)
        return false if placement_parent&.inbox?
        return false if @creative.origin_id.present? || (@creative.data || {}).key?("trigger")

        !@creative.children.exists?
      end

      def read_only?
        @creative.read_only_source? || @creative.archived_at.present? || @placement.archived_at.present?
      end

      def valid_input?
        @input.is_a?(String) && @input.valid_encoding? && !@input.match?(/[[:cntrl:]]/)
      end

      def workflow_data?
        (@creative.data || {}).key?("workflow") || (@creative.data || {}).key?("workflow_rule") ||
          @creative.children.where("data->>'kind' = ?", "workflow_rule").exists?
      end

      def admin_boundary?(target)
        target == "workflow" || @creative.workflow? || one_way?(target)
      end

      def admin?
        scope = @creative.persisted? ? @creative : @creative.parent
        scope ? scope.has_permission?(@user, :admin) : @creative.user == @user
      end

      # Rules are configured and resolved through their workflow parent, so an
      # irreversible conversion also needs admin there, as the rule editor does.
      def parent_admin?
        parent = @creative.parent
        parent.nil? || parent.has_permission?(@user, :admin)
      end

      def error(key)
        @creative.errors.add(:base, I18n.t("collavre.creatives.types.errors.#{key}"))
      end
    end
  end
end
