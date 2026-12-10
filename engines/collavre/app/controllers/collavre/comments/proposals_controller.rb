# frozen_string_literal: true

module Collavre
  module Comments
    # Decides a revision proposed in an inline thread (Comment::InlineThread):
    # apply selects the proposed version as the message, reject sets it aside.
    class ProposalsController < ApplicationController
      include Collavre::Comments::CommentScoping

      before_action :set_creative
      before_action :set_comment
      before_action :set_proposal
      before_action :authorize_decision!

      def apply
        outcome = decide { apply_proposal }
        return render json: { error: I18n.t("collavre.comments.inline_thread.proposal.#{outcome}") }, status: :conflict unless outcome == :applied

        render_message
      end

      def reject
        rejected = decide { !@proposal.applied? && @proposal.update!(rejected_at: Time.current) }
        return render json: { error: I18n.t("collavre.comments.inline_thread.proposal.already_applied") }, status: :conflict unless rejected

        @comment.broadcast_refresh_later
        render_message
      end

      private

      # Decisions on a message run one at a time, each on the proposal as the
      # one before left it: the copy loaded for authorization predates the
      # lock, and an overlapping reject must not be applied over.
      def decide
        @comment.with_lock do
          @proposal.reload
          yield
        end
      end

      # The message as it reads now, for the page that made the decision; every
      # other page gets the same render as a broadcast.
      def render_message
        render partial: "collavre/comments/comment", locals: { comment: @comment.reload }
      end

      # Never overwrite silently: a proposal written against a version the
      # message has since left is applied only when the user confirms.
      def apply_proposal
        return :already_applied if @proposal.applied?
        return :rejected if @proposal.rejected?
        return :stale if @proposal.stale? && !ActiveModel::Type::Boolean.new.cast(params[:force])

        @comment.update!(@proposal.comment_attributes)
        @proposal.update!(applied_at: Time.current)
        :applied
      end

      def set_proposal
        @proposal = @comment.comment_versions.proposals.find(params[:id])
      end

      # The person who asked for the revision decides it, as may anyone who
      # could switch the message's version anyway.
      def authorize_decision!
        return if @proposal.review_comment&.user == Current.user
        return if @comment.user == Current.user || @creative.has_permission?(Current.user, :admin)

        render json: { error: I18n.t("collavre.comments.not_owner") }, status: :forbidden
      end
    end
  end
end
