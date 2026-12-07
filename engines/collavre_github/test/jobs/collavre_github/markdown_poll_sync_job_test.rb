# frozen_string_literal: true

require_relative "../../test_helper"

module CollavreGithub
  class MarkdownPollSyncJobTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @creative = creatives(:tshirt)
      @account = Account.create!(user: @user, github_uid: "markdown-poll-job", login: "poll-job", token: "test-token")
      @root = Collavre::Creative.create!(description: "repo", parent: @creative, user: @user)
    end

    test "sweep polls only imported Markdown links without a registered webhook" do
      polled = link("owner/polled")
      link("owner/webhook", webhook_hook_id: 42)
      link("owner/disabled", markdown_sync_enabled: false)
      link("owner/not-imported", markdown_root_creative: nil)

      enqueued = []
      MarkdownPollSyncJob.stub(:perform_later, ->(id) { enqueued << id }) do
        MarkdownPollSweepJob.perform_now
      end

      assert_equal [ polled.id ], enqueued
    end

    test "poll runs the poll sync service as hidden sync history" do
      target = link("owner/polled")
      creative = @creative
      received = nil
      service = Object.new
      service.define_singleton_method(:call) { creative.update!(description: "Polled update") }

      MarkdownSync::PollSyncService.stub(:new, ->(repository_link:) { received = repository_link; service }) do
        MarkdownPollSyncJob.perform_now(target.id)
      end

      assert_equal target, received
      change_set = Collavre::CreativeChangeSet.order(:id).last
      assert_equal "sync", change_set.origin
    end

    test "poll skips missing or disabled links" do
      disabled = link("owner/disabled", markdown_sync_enabled: false)

      MarkdownSync::PollSyncService.stub(:new, ->(**) { flunk "service must not run" }) do
        assert_nil MarkdownPollSyncJob.perform_now(disabled.id)
        assert_nil MarkdownPollSyncJob.perform_now(-1)
      end
    end

    test "every Markdown sync writer shares one per-link concurrency group" do
      [ MarkdownPollSyncJob, MarkdownSyncJob, InitialMarkdownSyncJob ].each do |job_class|
        assert_equal MarkdownSyncJob::CONCURRENCY_GROUP, job_class.concurrency_group
      end
      assert_equal "link-7", MarkdownPollSyncJob.new(7).concurrency_key.split("/").last
      assert_equal "link-7", MarkdownSyncJob.new(7, {}).concurrency_key.split("/").last
      assert_equal "link-7", InitialMarkdownSyncJob.new(7).concurrency_key.split("/").last
      assert_equal :discard, MarkdownPollSyncJob.concurrency_on_conflict
    end

    test "sweep is scheduled every five minutes in every queue environment" do
      schedules = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)

      %w[production desktop development].each do |environment|
        task = schedules.fetch(environment).fetch("github_markdown_poll_sync")
        assert_equal "CollavreGithub::MarkdownPollSweepJob", task.fetch("class")
        assert_equal "every 5 minutes", task.fetch("schedule")
      end
    end

    private

    def link(full_name, markdown_sync_enabled: true, webhook_hook_id: nil, markdown_root_creative: @root)
      RepositoryLink.create!(
        creative: @creative,
        github_account: @account,
        repository_full_name: full_name,
        markdown_sync_enabled: markdown_sync_enabled,
        webhook_hook_id: webhook_hook_id,
        markdown_root_creative: markdown_root_creative
      )
    end
  end
end
