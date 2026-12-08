require "test_helper"

module Collavre
  class CommentQuoteAnchorsTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @document = Creative.create!(description: "<p>Document</p>", user: @user)
      @topic = Topic.create!(creative: @document, user: @user, name: "Doc chat")
    end

    test "stores anchors given as JSON and keeps only their known fields" do
      json = [
        { kind: "creative", text: "Doc", extra: "x",
          ranges: [ { id: @document.id.to_s, start: "0", end: 3, text: "Doc", junk: 1 } ] }
      ].to_json
      comment = quoting_message(quote_anchors: json)

      assert_equal [ { "kind" => "creative", "text" => "Doc",
                       "ranges" => [ { "id" => @document.id, "start" => 0, "end" => 3, "text" => "Doc" } ] } ],
                   comment.reload.quote_anchors
    end

    test "keeps a creative anchor's own creative id, only for creative anchors" do
      comment = quoting_message(quote_anchors: [
        { "kind" => "creative", "text" => "Slide A", "ranges" => [], "id" => @document.id.to_s },
        { "kind" => "creative", "text" => "Slide B", "ranges" => [], "id" => "x" },
        { "kind" => "creative", "text" => "Slide C", "ranges" => [], "id" => 0 },
        { "kind" => "comment", "text" => "Msg", "ranges" => [], "id" => 9 }
      ])

      assert_equal [
        { "kind" => "creative", "text" => "Slide A", "ranges" => [], "id" => @document.id },
        { "kind" => "creative", "text" => "Slide B", "ranges" => [] },
        { "kind" => "creative", "text" => "Slide C", "ranges" => [] },
        { "kind" => "comment", "text" => "Msg", "ranges" => [] }
      ], comment.reload.quote_anchors
    end

    test "drops anchors and ranges that do not make sense" do
      comment = quoting_message(quote_anchors: [
        { "kind" => "page", "text" => "x", "ranges" => [] },
        { "kind" => "comment", "text" => " ", "ranges" => [] },
        "not an anchor",
        { "kind" => "comment", "text" => "kept", "ranges" => [
          { "id" => 0, "start" => 0, "end" => 1 },
          { "id" => 5, "start" => -1, "end" => 1 },
          { "id" => 5, "start" => 3, "end" => 3 },
          { "id" => 5, "start" => "a", "end" => 1 },
          "bad",
          { "id" => 5, "start" => 1, "end" => 2 }
        ] }
      ])

      assert_equal [ { "kind" => "comment", "text" => "kept", "ranges" => [ { "id" => 5, "start" => 1, "end" => 2 } ] } ],
                   comment.reload.quote_anchors
    end

    test "caps anchor, range and text sizes" do
      long = "a" * (Comment::QuoteAnchors::MAX_TEXT_LENGTH + 5)
      ranges = Array.new(Comment::QuoteAnchors::MAX_RANGES + 3) { |i| { "id" => 1, "start" => i, "end" => i + 1, "text" => long } }
      anchors = Array.new(Comment::QuoteAnchors::MAX_ANCHORS + 2) { { "kind" => "comment", "text" => long, "ranges" => ranges } }
      stored = quoting_message(quote_anchors: anchors).reload.quote_anchors

      assert_equal Comment::QuoteAnchors::MAX_ANCHORS, stored.size
      assert_equal Comment::QuoteAnchors::MAX_RANGES, stored.first["ranges"].size
      assert_equal Comment::QuoteAnchors::MAX_TEXT_LENGTH, stored.first["text"].length
      assert_equal Comment::QuoteAnchors::MAX_TEXT_LENGTH, stored.first["ranges"].first["text"].length
    end

    test "nothing usable stores nil" do
      [ "{broken", "{}", [], nil, [ { "kind" => "page" } ] ].each do |value|
        assert_nil quoting_message(quote_anchors: value).reload.quote_anchors, value.inspect
      end
    end

    test "quote_source_payload covers quoting messages only" do
      assert_nil quoting_message.quote_source_payload

      anchors = [ { "kind" => "creative", "text" => "Doc", "ranges" => [] } ]
      quote = quoting_message(quoted_creative: @document, quoted_text: "Doc", quote_anchors: anchors)
      assert_equal({ creativeId: @document.id, commentId: nil, text: "Doc", anchors: anchors }, quote.quote_source_payload)

      legacy = quoting_message(quoted_comment: quote)
      assert_equal({ creativeId: nil, commentId: quote.id, text: nil, anchors: [] }, legacy.quote_source_payload)
    end

    private

    def quoting_message(**attrs)
      Comment.create!(creative: @document, topic: @topic, user: @user, content: "> quote", skip_dispatch: true, **attrs)
    end
  end
end
