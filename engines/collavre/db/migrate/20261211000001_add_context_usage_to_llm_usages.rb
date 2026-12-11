# frozen_string_literal: true

class AddContextUsageToLlmUsages < ActiveRecord::Migration[8.1]
  def change
    # What a runtime reports about its last model call, when the row's own
    # tokens total a whole run and so cannot size the context.
    add_column :llm_usages, :context_tokens, :bigint
    add_column :llm_usages, :context_window, :bigint
  end
end
