# frozen_string_literal: true

module Collavre
  class Creative < ApplicationRecord
    module HistoryTrackable
      extend ActiveSupport::Concern

      included do
        around_save :record_change_history
        before_destroy :record_destroy_history
        # A hard delete makes the history actor-only, so files only history
        # retains must leave the CDN too (creative files evict on their own).
        after_destroy :evict_cached_history_files

        has_many :creative_changes, class_name: "Collavre::CreativeChange", dependent: nil
      end

      def complete_self_and_descendants!
        targets = self_and_descendants.where(origin_id: nil)
        completing = containers_completing(targets)
        Creatives::History.record_bulk(targets, operation: "update") do
          targets.update_all(progress: 1.0, updated_at: Time.current)
        end
        announce_subtree_approval
        enqueue_bulk_completed(completing)
      end

      def archived?
        archived_at.present?
      end

      def archive!
        mutate_archive_family(archived_at: Time.current, operation: "archive")
      end

      def archive_placement_subtree!
        targets = self_and_descendants.where(archived_at: nil)
        mutate_archive_targets(targets, archived_at: Time.current, operation: "archive")
      end

      def unarchive!
        mutate_archive_family(archived_at: nil, operation: "unarchive")
      end

      def archive_family
        self.class.where(id: archive_family_ids)
      end

      private

      def mutate_archive_family(archived_at:, operation:)
        mutate_archive_targets(archive_targets(archived_at), archived_at: archived_at, operation: operation)
      end

      def mutate_archive_targets(targets, archived_at:, operation:)
        affected_ids = []
        self.class.transaction do
          affected_ids = targets.pluck(:id)
          parent_ids = progress_parent_ids(targets)
          announce_subtree_archive(archived_at.present?) do
            Creatives::History.record_bulk(targets, operation: operation) do
              targets.update_all(archived_at: archived_at)
            end
          end
          refresh_archive_parent_progress(parent_ids)
        end
        CreativeTreeInvalidationJob.perform_later(affected_ids) if affected_ids.any?
      end

      def archive_targets(archived_at)
        scope = archive_family
        archived_at ? scope.where(archived_at: nil) : scope.where.not(archived_at: nil)
      end

      # Parents whose rollup the archived targets count toward. A linked shell
      # takes its origin's type, so shells are resolved in Ruby.
      def progress_parent_ids(targets)
        placed = targets.where.not(parent_id: nil)
        own = placed.where(origin_id: nil).counting_toward_progress.distinct.pluck(:parent_id)
        shells = placed.where.not(origin_id: nil).includes(:origin).select(&:counts_toward_progress?).map(&:parent_id)
        own | shells
      end

      def refresh_archive_parent_progress(parent_ids)
        reload
        self.class.where(id: parent_ids).find_each do |affected_parent|
          Creatives::ProgressService.new(affected_parent).update_progress_from_children!
        end
      end

      def record_change_history(&block)
        Creatives::History.capture(self, &block)
      end

      def record_destroy_history
        Creatives::History.record(
          self,
          operation: "destroy",
          before: Creatives::History.snapshot(self),
          after: {}
        )
      end

      def evict_cached_history_files
        CdnInvalidation.invalidate_blob_ids(
          ActiveStorage::Attachment.where(record_type: CreativeChange.name, name: "history_files",
                                          record_id: CreativeChange.where(creative_id: id).select(:id)).select(:blob_id)
        )
      end

      def archive_family_ids
        origin = effective_origin(Set.new)
        family = [ self, origin, *linked_creatives, *origin.linked_creatives ].uniq
        family.flat_map { |creative| creative.self_and_descendants.pluck(:id) }.uniq
      end
    end
  end
end
