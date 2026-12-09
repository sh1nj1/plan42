# frozen_string_literal: true

module Collavre
  class ActivityLog < ApplicationRecord
    self.table_name = "activity_logs"

    belongs_to :creative, class_name: "Collavre::Creative", optional: true
    belongs_to :user, class_name: Collavre.configuration.user_class_name, optional: true
    belongs_to :comment, class_name: "Collavre::Comment", optional: true

    # The calls this log records (Recorder#attach); accounting history.
    has_many :llm_usages, class_name: "Collavre::LlmUsage", inverse_of: false

    validates :activity, presence: true

    def execution_location
      ExecutionLocation.latest(llm_usages)
    end
  end
end
