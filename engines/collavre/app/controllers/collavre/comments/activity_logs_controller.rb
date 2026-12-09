module Collavre
  module Comments
    class ActivityLogsController < ApplicationController
      include CommentScoping
      helper Collavre::ActivityLogsHelper

      before_action :set_creative
      before_action :set_comment

      def show
        @activity_logs = @comment.activity_logs.includes(llm_usages: :agent_gateway).order(created_at: :desc)
        render partial: "collavre/comments/activity_log_details", locals: { activity_logs: @activity_logs, comment: @comment }
      end
    end
  end
end
