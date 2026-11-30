# frozen_string_literal: true

module Collavre
  module Creatives
    # Handles creative destruction with optional recursive child deletion.
    class DestroyService
      def initialize(creative:, user:, delete_with_children: false)
        @creative = creative
        @user = user
        @delete_with_children = delete_with_children
      end

      # Returns the ids of every creative the call removed, including links that
      # went with a destroyed origin, so clients can drop exactly those nodes.
      def call
        candidate_ids = removal_candidate_ids
        if @delete_with_children
          destroy_descendants_recursively(@creative)
        else
          reparent_children
        end

        CreativeShare.where(creative: @creative).destroy_all
        @creative.destroy
        candidate_ids - Creative.where(id: candidate_ids).pluck(:id)
      end

      private

      def removal_candidate_ids
        ids = [ @creative.id ]
        ids.concat(@creative.descendant_ids) if @delete_with_children
        frontier = ids
        while (frontier = Creative.where(origin_id: frontier).where.not(id: ids).pluck(:id)).any?
          ids.concat(frontier)
        end
        ids
      end

      def reparent_children
        parent = @creative.parent
        @creative.children.each { |child| child.update(parent: parent) }
      end

      def destroy_descendants_recursively(creative)
        # A linked shell resolves children through its origin; never cascade into the origin's tree.
        return if creative.origin_id.present?

        creative.children_with_permission(@user, :admin).each do |child|
          destroy_descendants_recursively(child)
          CreativeShare.where(creative: child).destroy_all
          child.destroy
        end
      end
    end
  end
end
