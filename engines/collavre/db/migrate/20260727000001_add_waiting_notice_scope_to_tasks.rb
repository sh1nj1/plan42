class AddWaitingNoticeScopeToTasks < ActiveRecord::Migration[8.0]
  def change
    # Which kind of "⏳" notice speaks for this waiter, recorded when the row is
    # created rather than inferred later from whichever notices happen to exist.
    # A waiter commits before its notice does, so the inference is wrong for the
    # length of that gap. Nullable: rows parked before this column keep the old
    # behaviour, which reads the surviving notices.
    add_column :tasks, :waiting_notice_scope, :string
  end
end
