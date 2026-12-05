# frozen_string_literal: true

module Collavre
  module Creatives
    class TypeTransition
      MAX_LENGTH = 64

      # Canonical spelling of a type input: NFKC, trimmed, single spaces, lowercase.
      def self.normalize(input)
        input.unicode_normalize(:nfkc).strip.gsub(/[[:space:]]+/, " ").downcase
      end

      def initialize(creative, input, user, placement: nil)
        @creative, @input, @user = creative, input, user
        @placement = placement || creative
      end

      def apply
        return error(:invalid) unless valid_input?

        target = self.class.normalize(@input)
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
        return true unless one_way?(target)

        admin? && parent_admin?
      end

      # A protected type is never left; :both types are never entered either.
      def convertible?(target)
        CreativeTypes.protection(@creative.creative_type) == :none && CreativeTypes.protection(target) != :both
      end

      def one_way?(target)
        CreativeTypes.protection(target) == :one_way
      end

      # A one-way type (a workflow rule) is a leaf configured through its own
      # editor: it lives under an active ordinary document (not the root, an
      # inbox or another rule), outside inboxes, and has nothing it would orphan.
      def one_way_compatible?
        parent = @creative.parent&.effective_origin(Set.new)
        return false unless parent && parent.archived_at.nil? && !parent.inbox? && !parent.workflow_rule?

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

      # Rule settings on a non-rule would silently become live on conversion.
      def workflow_data?
        (@creative.data || {}).key?("workflow_rule")
      end

      def admin?
        scope = @creative.persisted? ? @creative : @creative.parent
        scope ? scope.has_permission?(@user, :admin) : @creative.user == @user
      end

      # A rule takes effect wherever its parent document is connected as
      # context, so an irreversible conversion also needs admin on that
      # document, as the rule editor does. Otherwise a writer could plant a
      # rule in a document others rely on.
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
