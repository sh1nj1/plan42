module Collavre
  class Creative < ApplicationRecord
    # Context creatives injected into AI prompts: direct and inherited IDs, the
    # disabled set, and the user-arranged display/injection order.
    #
    # System contexts (data["system_context_ids"]) are registered by features
    # such as PDD rather than by users. They are inherited like ordinary
    # contexts, always come first, and cannot be added or reordered through the
    # context settings; disabling them works like any other context. A person
    # with write access can take one off the creative that registered it
    # (remove_system_context).
    module Contextual
      extend ActiveSupport::Concern

      # Returns the directly-configured context creative IDs for this creative.
      def context_ids
        data.is_a?(Hash) ? context_id_list(data["context_ids"]) : []
      end

      # Returns the directly-configured disabled context IDs for this creative.
      def disabled_context_ids
        data.is_a?(Hash) ? context_id_list(data["disabled_context_ids"]) : []
      end

      # Returns the system context IDs registered directly on this creative.
      def system_context_ids
        data.is_a?(Hash) ? context_id_list(data["system_context_ids"]) : []
      end

      # Contexts this creative lists itself: system ones first, then the user's.
      def linked_context_ids
        (system_context_ids + context_ids).uniq
      end

      # System contexts of this creative and its ancestors, outermost first.
      def effective_system_context_ids(visited_ids = Set.new)
        return [] if visited_ids.include?(id)

        visited_ids.add(id)
        ((parent&.effective_system_context_ids(visited_ids) || []) + system_context_ids).uniq
      end

      # Adds +context_id+ to this creative's system contexts (idempotent).
      # Callers save the record; nothing is persisted here.
      def add_system_context_id(context_id)
        return if context_id == id || system_context_ids.include?(context_id)

        self.data = (data.is_a?(Hash) ? data : {}).merge("system_context_ids" => system_context_ids + [ context_id ])
      end

      # Takes +context_id+ off this creative's own system contexts, under the row
      # lock like the other context settings. Its saved on/off state goes with
      # it unless an ancestor still supplies the context. Returns false when
      # this creative does not register it (e.g. it is inherited).
      def remove_system_context(context_id)
        with_lock do
          next false unless system_context_ids.include?(context_id)

          update(data: data_without_system_context(context_id))
        end
      end

      # Returns the effective context IDs: own + inherited from ancestors (deduplicated).
      def effective_context_ids(visited_ids = Set.new)
        return [] if visited_ids.include?(id)

        visited_ids.add(id)
        own = linked_context_ids
        parent_ctx = parent&.effective_context_ids(visited_ids) || []
        (own + parent_ctx).uniq
      end

      # Returns the effective disabled context IDs: own + inherited from ancestors (deduplicated).
      def effective_disabled_context_ids(visited_ids = Set.new)
        return [] if visited_ids.include?(id)

        visited_ids.add(id)
        own = disabled_context_ids
        parent_disabled = parent&.effective_disabled_context_ids(visited_ids) || []
        (own + parent_disabled).uniq
      end

      # Returns the user-arranged context order saved on this creative.
      def context_order
        data.is_a?(Hash) ? context_id_list(data["context_order"]) : []
      end

      # Returns effective context IDs (excluding self) in the order shown in the
      # chat context bar and injected into AI prompts. Ancestors' arrangement
      # always wins: contexts inherited from the parent keep the parent's order,
      # and only contexts newly added on this creative follow its own saved
      # order (they may sit between inherited ones). System contexts precede
      # all of them.
      def ordered_context_ids
        system_ids = effective_system_context_ids - [ id ]
        system_ids + (arranged_context_ids(Set.new, id) - system_ids)
      end

      # Contexts arranged by ancestors or by the system; their order cannot be
      # changed here.
      def inherited_ordered_context_ids
        system_ids = effective_system_context_ids - [ id ]
        system_ids + ((parent&.arranged_context_ids(Set[id]) || []) - system_ids)
      end

      # Returns context creatives (excludes self to avoid duplication).
      def context_creatives
        ids = effective_context_ids
        ids -= [ id ]
        Creative.where(id: ids)
      end

      # Applies the chat context bar settings present in +settings+ (context_ids,
      # context_order, disabled_context_ids, disabled_self_context). The row is
      # locked and reloaded first so concurrent requests (e.g. another tab
      # removing a context while this one reorders) merge into the latest data
      # instead of overwriting it with a stale copy.
      def update_context_settings(settings)
        settings = settings.to_h.with_indifferent_access
        with_lock { update(data: context_settings_data(settings)) }
      end

      protected

      # +hidden_id+ (the viewing creative itself) is dropped before slots are
      # assigned, so a hidden inherited ID cannot take a visible context's slot.
      def arranged_context_ids(visited_ids = Set.new, hidden_id = nil)
        return [] if visited_ids.include?(id)

        visited_ids.add(id)
        inherited = (parent&.arranged_context_ids(visited_ids) || []) - [ hidden_id ]
        arrange_own_contexts(inherited, context_ids - inherited - [ hidden_id ])
      end

      private

      # Sorts by this creative's saved order to pick the slots of its own new
      # contexts, then refills the remaining slots with the inherited contexts
      # in the ancestors' order.
      def arrange_own_contexts(inherited, own_new)
        order = context_order
        return inherited + own_new if order.empty? || own_new.empty?

        rank = order.each_with_index.to_h
        slots = (inherited + own_new).each_with_index.sort_by { |cid, index| [ rank.fetch(cid, order.size), index ] }
        queue = inherited.dup
        slots.map { |cid, _| own_new.include?(cid) ? cid : queue.shift }
      end

      def data_without_system_context(context_id)
        new_data = data.merge("system_context_ids" => system_context_ids - [ context_id ])
        new_data.delete("system_context_ids") if new_data["system_context_ids"].empty?
        unless context_ids.include?(context_id) || parent&.effective_context_ids&.include?(context_id)
          new_data["disabled_context_ids"] = disabled_context_ids - [ context_id ]
          new_data.delete("disabled_context_ids") if new_data["disabled_context_ids"].empty?
        end
        new_data
      end

      def context_settings_data(settings)
        new_data = (data || {}).dup
        apply_context_ids_setting(new_data, settings) if settings.key?(:context_ids)
        apply_context_order_setting(new_data, settings[:context_order]) if settings.key?(:context_order)
        new_data.delete("context_order") if new_data.key?("context_order") && new_data["context_order"].empty?
        apply_disabled_context_setting(new_data, settings[:disabled_context_ids]) if settings.key?(:disabled_context_ids)
        apply_disabled_self_context_setting(new_data, settings[:disabled_self_context]) if settings.key?(:disabled_self_context)
        new_data
      end

      # Metadata is free-form JSON, so drop anything that is not a positive ID
      # and normalize digit strings to integers for membership checks.
      def context_id_list(values)
        Array(values).filter_map { |v| v.to_i if v.is_a?(Integer) || v.to_s.match?(/\A\d+\z/) }.select(&:positive?).uniq
      end

      # Keeps only IDs that are still effective contexts under the lock, so a
      # stale reorder from another tab cannot resurrect a just-removed context.
      def apply_context_order_setting(new_data, requested)
        own_ids = context_id_list(new_data["context_ids"])
        effective = own_ids + (parent&.effective_context_ids || [])
        new_data["context_order"] = (context_id_list(requested) & effective) - effective_system_context_ids
      end

      # A removed context must not keep its old slot in context_order, or
      # re-adding it later would restore that slot instead of appending it.
      # IDs still inherited from an ancestor remain visible, so they keep theirs.
      # System contexts are kept apart, so a request cannot add or drop them.
      def apply_context_ids_setting(new_data, settings)
        new_ids = context_id_list(settings[:context_ids]) - effective_system_context_ids
        removed_ids = context_ids - new_ids - (parent&.effective_context_ids || [])
        new_data["context_order"] = context_order - removed_ids if removed_ids.any? && new_data.key?("context_order")
        new_data["context_ids"] = new_ids
      end

      # Only this creative's own disabled IDs are stored; ones inherited from
      # ancestors stay with the ancestor.
      def apply_disabled_context_setting(new_data, requested)
        parent_disabled = parent&.effective_disabled_context_ids || []
        inherited_only = parent_disabled - disabled_context_ids
        new_data["disabled_context_ids"] = context_id_list(requested) - inherited_only
        new_data.delete("disabled_context_ids") if new_data["disabled_context_ids"].empty?
      end

      def apply_disabled_self_context_setting(new_data, value)
        if ActiveModel::Type::Boolean.new.cast(value)
          new_data["disabled_self_context"] = true
        else
          new_data.delete("disabled_self_context")
        end
      end
    end
  end
end
