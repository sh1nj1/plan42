require "test_helper"

class QuotaExceededErrorTest < ActiveSupport::TestCase
  test "accepts delta seconds and HTTP dates regardless of header case" do
    freeze_time do
      [ [ "Retry-After", "120" ], [ "retry-after", 2.minutes.from_now.httpdate ] ].each do |key, value|
        assert_equal 2.minutes.from_now, classify(headers: { key => value }).reset_at
      end
    end
  end

  test "missing malformed past and unreasonable reset times use bounded fallback" do
    [ nil, "", "-1", "0", "tomorrow", "1.5", "9" * 200, 1.day.ago.httpdate, (15.days.to_i).to_s ].each do |value|
      assert_nil classify(headers: { "Retry-After" => value }).reset_at
    end
  end

  test "recognizes the proxy SSE envelope whatever synthetic HTTP status it carries" do
    assert_instance_of Collavre::Quota::ExceededError, classify(status: 400)
  end

  test "real RubyLLM SSE parser keeps the quota envelope while mapping its code to HTTP 429" do
    config = RubyLLM.config.dup
    config.openai_api_key = "test-key"
    protocol = RubyLLM::Protocols::ChatCompletions.new(RubyLLM::Providers::OpenAI.new(config), model: nil)
    handler = protocol.send(:build_on_data_handler) { flunk "error must not be a completion chunk" }
    body = { "error" => { "code" => "insufficient_quota", "type" => "invalid_request_error", "message" => "Usage limit reached" } }
    error = assert_raises(RubyLLM::RateLimitError) do
      handler.call("data: #{body.to_json}\n\n", 0, Faraday::Env.from(status: 200))
    end
    assert_equal 429, error.response.status
    assert_instance_of Collavre::Quota::ExceededError, Collavre::Quota::ExceededError.from_response(error)
  end

  test "does not confuse rate limits billing or unstructured errors with session quota" do
    assert_nil classify(code: "rate_limit_exceeded")
    assert_nil classify(message: "Please check billing and credit balance")
    assert_nil Collavre::Quota::ExceededError.from_response(StandardError.new("insufficient_quota"))
    [ "not json", "[]", "null", { "error" => "insufficient_quota" } ].each do |body|
      assert_nil Collavre::Quota::ExceededError.from_response(RubyLLM::Error.new(response: Faraday::Response.new(body: body)))
    end
  end

  test "recognizes Claude five-hour quota and uses the next reset in its stated timezone" do
    reset = Time.utc(2026, 11, 19, 20, 40) # 05:40 in Seoul on November 20
    travel_to(reset - 4.hours) do
      assert_equal reset, classify_claude.reset_at
    end
    travel_to(reset - 8.hours) do
      assert_equal reset - 4.hours, classify_claude(reset: "1:40am (Asia/Seoul)").reset_at
    end
    travel_to(Time.utc(2026, 11, 20, 6)) do
      assert_equal Time.utc(2026, 11, 20, 8, 40), classify_claude(reset: "5:40pm (Asia/Seoul)").reset_at
    end
    travel_to(reset + 30.seconds) do
      assert_equal Time.current, classify_claude.reset_at
    end
    travel_to(reset + 1.minute) do
      assert_nil classify_claude.reset_at
    end
  end

  test "prefers a valid Retry-After header and falls back to the Claude reset for an invalid header" do
    travel_to(Time.utc(2026, 11, 19, 18)) do
      assert_equal 2.minutes.from_now, classify_claude(headers: { "Retry-After" => "120" }).reset_at
      assert_equal Time.utc(2026, 11, 19, 20, 40), classify_claude(headers: { "Retry-After" => "0" }).reset_at
    end
  end

  test "uses existing backoff when the Claude reset clock or timezone is unusable" do
    [ "13:40am (Asia/Seoul)", "5:60am (Asia/Seoul)", "5:40am (Unknown/Zone)", "5:40am" ].each do |reset|
      assert_nil classify_claude(reset: reset).reset_at
    end
  end

  test "recognizes the Fable limit with a dated reset and trailing CLI guidance" do
    travel_to(Time.utc(2026, 11, 29)) do
      message = "Claude run failed: subtype=success: You've hit your Fable limit · resets " \
                "Dec 2 at 11am (Asia/Seoul). Switch to another model, or manage usage credits."
      assert_equal Time.utc(2026, 12, 2, 2), classify(code: "rate_limit_exceeded", message: message).reset_at
    end
  end

  test "dated Claude resets cross the year boundary and reject invalid or remote dates" do
    travel_to(Time.utc(2026, 12, 29)) do
      assert_equal Time.utc(2027, 1, 2, 2), classify_claude(reset: "Jan 2 at 11am (Asia/Seoul)").reset_at
      [ "Foo 1", "Feb 30", "Jan 30", "Dec 28" ].each do |date|
        assert_nil classify_claude(reset: "#{date} at 11am (Asia/Seoul)").reset_at
      end
    end
  end

  test "session-cap-only classification accepts just the Claude session cap" do
    claude = "Claude run failed: subtype=success: You've hit your 5-hour limit · resets 4:10am (Asia/Seoul)"
    travel_to(Time.utc(2026, 12, 2, 16, 52)) do
      [ "rate_limit_exceeded", "insufficient_quota" ].each do |code|
        error = classify(code: code, message: claude, session_cap_only: true)
        assert_equal Time.utc(2026, 12, 2, 19, 10), error.reset_at
      end
      assert_nil classify(code: "server_error", message: claude, session_cap_only: true)
    end
    assert_nil classify(session_cap_only: true)
    assert_nil classify(code: "rate_limit_exceeded", session_cap_only: true)
  end

  private

  def classify_claude(reset: "5:40am (Asia/Seoul)", headers: {})
    classify(status: 429, code: "rate_limit_exceeded", headers: headers,
             message: "Claude run failed: subtype=success: You've hit your 5-hour limit · resets #{reset}")
  end

  def classify(headers: {}, status: 429, code: "insufficient_quota", message: "Usage limit reached", session_cap_only: false)
    response = Faraday::Response.new(status: status, response_headers: headers,
                                    body: { "error" => { "code" => code, "message" => message } }.to_json)
    Collavre::Quota::ExceededError.from_response(RubyLLM::Error.new(response: response), session_cap_only: session_cap_only)
  end
end
