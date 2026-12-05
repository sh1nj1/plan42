require "test_helper"

module Collavre
  class CreativeRootIndexTest < ActiveSupport::TestCase
    test "user-scoped root query seeks the composite index in sequence order" do
      user = users(:one)
      connection = Creative.connection
      index = connection.indexes(:creatives).find { |i| i.name == "index_creatives_on_user_parent_sequence" }

      assert_equal %w[user_id parent_id sequence], index&.columns
      assert_not connection.indexes(:creatives).any? { |i| i.columns == [ "user_id" ] },
        "the single-column user_id index is a redundant prefix of the composite index"
      skip "query plan assertion is SQLite-specific" unless connection.adapter_name == "SQLite"

      sql = Creative.where(user: user).roots.where(archived_at: nil).to_sql
      plan = connection.select_all("EXPLAIN QUERY PLAN #{sql}").rows.map(&:last).join(" | ")

      assert_includes plan, "index_creatives_on_user_parent_sequence"
      assert_no_match(/TEMP B-TREE/, plan)
    end
  end
end
