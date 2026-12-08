class AddQuoteAnchorsToComments < ActiveRecord::Migration[8.0]
  def change
    # Where each quote of a message sits in its source: per quote, the quoted
    # text plus {id, start, end} text offsets in the source creative or comment.
    add_column :comments, :quote_anchors, :json
  end
end
