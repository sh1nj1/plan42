require "test_helper"
require_relative "../support/gateway_tunnel_test_helper"

class GatewayTunnelControllerTest < ActionDispatch::IntegrationTest
  include GatewayTunnelTestHelper

  setup do
    @gateway = create_reverse_gateway
    @auth = { "Authorization" => "Bearer #{gateway_credential(@gateway)}", "X-Gateway-Name" => "office-1" }
  end

  teardown { Rails.cache.clear }

  test "register exchanges a one-time token for a credential" do
    gateway = create_reverse_gateway(name: "Second", connected: false)
    token = gateway.issue_tunnel_registration_token!

    post "/gateway_tunnel/register", params: { registration_token: token, name: "office-2", version: "0.1.0" }, as: :json

    assert_response :success
    assert_equal gateway.id, response.parsed_body["gateway_id"]
    assert_equal gateway, Collavre::AgentGateway.find_by_tunnel_credential(response.parsed_body["credential"])

    post "/gateway_tunnel/register", params: { registration_token: token }, as: :json
    assert_response :unauthorized
    assert_equal "Invalid or expired registration token", response.parsed_body.dig("error", "message")
  end

  test "pause sleeps" do
    assert_equal 0, Collavre::GatewayTunnelController.pause(0)
  end

  test "register is rate limited" do
    10.times { post "/gateway_tunnel/register", params: { registration_token: "nope" }, as: :json }
    post "/gateway_tunnel/register", params: { registration_token: "nope" }, as: :json

    assert_response :too_many_requests
  end

  test "polling requires a live credential" do
    get "/gateway_tunnel/jobs"
    assert_response :unauthorized

    @gateway.revoke_tunnel_credential!
    get "/gateway_tunnel/jobs", headers: @auth
    assert_response :unauthorized
  end

  test "a poll with nothing queued answers 204 and counts as a heartbeat" do
    @gateway.update_columns(tunnel_last_seen_at: 1.minute.ago)

    get "/gateway_tunnel/jobs", params: { capacity: 2, wait: 0 }, headers: @auth

    assert_response :no_content
    assert_predicate @gateway.reload, :tunnel_connected?
  end

  test "a poll returns up to capacity jobs as plain HTTP requests" do
    jobs = Array.new(3) { create_tunnel_job(@gateway) }

    get "/gateway_tunnel/jobs", params: { capacity: 2, wait: 0 }, headers: @auth

    assert_response :success
    assert_equal jobs.first(2).map(&:public_id), response.parsed_body["jobs"].pluck("id")
    assert_equal %w[id method path headers body_base64].sort, response.parsed_body["jobs"].first.keys.sort
  end

  test "a long poll holds until a job is queued" do
    pauses = []
    Collavre::GatewayTunnelController.stub(:pause, ->(seconds) { pauses << seconds; create_tunnel_job(@gateway) }) do
      get "/gateway_tunnel/jobs", params: { wait: 60 }, headers: @auth
    end

    assert_response :success
    assert_equal [ Collavre::GatewayTunnelController::POLL_INTERVAL ], pauses
    assert_equal 1, response.parsed_body["jobs"].size
  end

  test "an inactive gateway is polled but handed nothing" do
    create_tunnel_job(@gateway)
    @gateway.update_columns(active: false)

    get "/gateway_tunnel/jobs", headers: @auth

    assert_response :no_content
  end

  test "events stream into the job and repeated seqs are ignored" do
    job = claimed_job
    events = [
      { seq: 0, type: "head", status: 200, headers: { "content-type" => "text/event-stream" } },
      { seq: 1, type: "chunk", data_base64: Base64.strict_encode64("data: hi\n\n") }
    ]

    post_events(job, events)
    assert_response :success
    post_events(job, events + [ { seq: 2, type: "end" } ])
    assert_response :success

    job.reload
    assert_predicate job, :completed?
    assert_equal 200, job.response_status
    assert_equal({ "content-type" => "text/event-stream" }, job.response_headers)
    assert_equal [ "data: hi\n\n" ], job.chunks.order(:seq).pluck(:data)
    assert_equal 3, job.next_seq
  end

  test "an empty batch is a heartbeat that renews the lease" do
    job = claimed_job
    job.update_columns(lease_expires_at: 1.second.from_now, last_event_at: 20.seconds.ago)

    post_events(job, [])

    assert_response :success
    job.reload
    assert_predicate job, :leased?
    assert_operator job.lease_expires_at, :>, 20.seconds.from_now
    assert_operator job.last_event_at, :>, 5.seconds.ago
  end

  test "a cancelled, failed or finished job answers 410" do
    job = claimed_job
    job.cancel!

    post_events(job, [])
    assert_response :gone

    stale = claimed_job
    stale.update_columns(state: Collavre::GatewayTunnelJob.states["running"], last_event_at: 1.minute.ago)
    post_events(stale, [ { seq: 0, type: "chunk", data_base64: "" } ])
    assert_response :gone
    assert_predicate stale.reload, :failed?
    assert_equal "Gateway stopped responding", stale.error_message

    queued = create_tunnel_job(@gateway)
    post_events(queued, [])
    assert_response :gone
  end

  test "unknown jobs and other gateways' jobs answer 404" do
    other = create_reverse_gateway(name: "Other")
    post "/gateway_tunnel/jobs/#{create_tunnel_job(other).public_id}/events", params: { events: [] }, headers: @auth, as: :json
    assert_response :not_found

    post "/gateway_tunnel/jobs/nope/events", params: { events: [] }, headers: @auth, as: :json
    assert_response :not_found
  end

  test "malformed batches are rejected without side effects" do
    job = claimed_job

    post_events(job, [ { seq: 1, type: "end" } ])
    assert_response :conflict

    post "/gateway_tunnel/jobs/#{job.public_id}/events", params: { events: "x" }, headers: @auth, as: :json
    assert_response :unprocessable_entity

    post_events(job, [ { seq: 0, type: "bogus" } ])
    assert_response :unprocessable_entity
    assert_equal 0, job.reload.next_seq
    assert_predicate job, :leased?
  end

  private

  def claimed_job
    job = create_tunnel_job(@gateway)
    Collavre::GatewayTunnelJob.claim(@gateway, 1)
    job.reload
  end

  def post_events(job, events)
    post "/gateway_tunnel/jobs/#{job.public_id}/events", params: { events: events }, headers: @auth, as: :json
  end
end
