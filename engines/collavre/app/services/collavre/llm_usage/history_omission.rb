# frozen_string_literal: true

module Collavre
  class LlmUsage
    # Chat history comments each task's prompts left out, summed from the
    # history_omitted figure AiAgentService logs on prompt_generated actions.
    # Tasks without that figure (session agents before it existed, failed
    # builds) are absent so the report can show them as unknown, not zero.
    module HistoryOmission
      module_function

      def by_task(task_ids)
        return {} if task_ids.empty?

        TaskAction.where(task_id: task_ids, action_type: "prompt_generated")
                  .where(Arel.sql("#{extract} IS NOT NULL"))
                  .group(:task_id).sum(Arel.sql("CAST(#{extract} AS INTEGER)"))
      end

      def extract
        if TaskAction.connection.adapter_name == "PostgreSQL"
          "(payload->>'history_omitted')"
        else
          "json_extract(payload, '$.history_omitted')"
        end
      end
    end
  end
end
