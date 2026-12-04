require "test_helper"

module Creatives
  class TreeBuilderTest < ActiveSupport::TestCase
    class FakeViewContext
      include Rails.application.routes.url_helpers

      def embed_youtube_iframe(_content)
        "<iframe></iframe>"
      end

      def render_creative_progress(_creative, select_mode: false, has_children: nil, can_write: nil, can_feedback: nil, unread_count: nil, cron_tasks: [], can_delete_cron: nil)
        "<progress data-select='#{select_mode}'></progress><cron-badge count='#{cron_tasks.size}' can-delete='#{can_delete_cron}'></cron-badge>"
      end

      # Mirrors ApplicationHelper#svg_tag's options-hash signature: linked rows
      # render the origin link icon with `class:`, which a keyword-only double
      # rejects.
      def svg_tag(name, options = {})
        "<svg data-name='#{name}' data-class='#{options[:class] || options[:className]}' " \
          "data-width='#{options[:width]}' data-height='#{options[:height]}'></svg>"
      end

      def link_to(_path, *args)
        block_given? ? yield : ""
      end

      def creative_path(creative)
        "/creatives/#{creative.id}"
      end

      def children_creative_path(creative, level:, select_mode:)
        "/creatives/#{creative.id}/children?level=#{level}&select_mode=#{select_mode}"
      end

      # Engine route proxy
      def collavre
        self
      end
    end

    setup do
      @user = users(:one)
      @view_context = FakeViewContext.new
    end

    test "nodes carry the automation indicators of the rendered rows" do
      rule_doc = Collavre::Creative.create!(user: @user, description: "Rules")
      Collavre::Creative.create!(user: @user, parent: rule_doc, description: "Rule", data: { "kind" => "workflow_rule" })
      linked = Collavre::Creative.create!(user: @user, description: "Tasks", data: { "context_ids" => [ rule_doc.id ] })
      plain = Collavre::Creative.create!(user: @user, description: "Plain")

      nodes = build_tree_builder.build([ linked, plain ])

      assert_equal({ rule_count: 1, loop: nil }, nodes.first.dig(:inline_editor_payload, :automation))
      assert nodes.last[:inline_editor_payload].key?(:automation)
      assert_nil nodes.last.dig(:inline_editor_payload, :automation)
    end

    test "skips creatives not in allowed_creative_ids" do
      parent = nil
      child = nil
      perform_enqueued_jobs do
        parent = Creative.create!(user: @user, progress: 0.1, description: "Parent")
        child = Creative.create!(user: @user, parent: parent, progress: 0.3, description: "Child")
      end

      # Only child is in allowed_creative_ids (simulating FilterPipeline result without ancestor)
      allowed_ids = Set.new([ child.id.to_s ])
      builder = build_tree_builder(allowed_creative_ids: allowed_ids)
      nodes = builder.build([ parent ])

      # Parent is skipped, child is rendered at level 1
      assert_equal [ child.id ], nodes.pluck(:id)
      assert_equal [ 1 ], nodes.pluck(:level)
    end

    test "shows ancestors when included in allowed_creative_ids" do
      parent = nil
      child = nil
      perform_enqueued_jobs do
        parent = Creative.create!(user: @user, progress: 0.1, description: "Parent")
        child = Creative.create!(user: @user, parent: parent, progress: 0.3, description: "Child")
      end

      # Both parent and child are in allowed_creative_ids (normal FilterPipeline result with ancestors)
      allowed_ids = Set.new([ parent.id.to_s, child.id.to_s ])
      builder = build_tree_builder(allowed_creative_ids: allowed_ids)
      nodes = builder.build([ parent ])

      # Parent is shown at level 1, child is shown as its children
      assert_equal [ parent.id ], nodes.pluck(:id)
      assert_equal [ 1 ], nodes.pluck(:level)
    end

    test "reserves space for existing attachment images in rendered descriptions" do
      png = Rails.root.join("engines/collavre/test/fixtures/files/small.png")
      blob = File.open(png) do |io|
        ActiveStorage::Blob.create_and_upload!(
          io: io, filename: "attachment.png", content_type: "image/png",
          metadata: { "width" => 1200, "height" => 800, "analyzed" => true }
        )
      end
      public_path = "/public-assets/blobs/#{blob.signed_id}/attachment.png"
      proxy_path = "https://example.test/rails/active_storage/blobs/proxy/#{blob.signed_id}/attachment.png"
      html = <<~HTML
        <img src="#{public_path}">
        <img src="#{proxy_path}">
        <img src="#{public_path}" width="200">
        <img src="https://example.test/external.png">
      HTML
      creative = Creative.create!(user: @user, description: html)
      creative.files.attach(blob) unless creative.files_blobs.include?(blob)
      linked = Creative.create!(user: @user, origin: creative)
      @view_context.define_singleton_method(:embed_youtube_iframe) { |content| content }

      node = build_tree_builder.build([ linked ]).first
      images = Nokogiri::HTML5.fragment(node.dig(:templates, :description_html)).css("img")

      assert_equal [ [ "1200", "800" ], [ "1200", "800" ], [ "200", nil ], [ nil, nil ] ],
        images.map { |image| [ image["width"], image["height"] ] }
      assert_equal creative.description, node.dig(:inline_editor_payload, :description_raw_html)
    end

    test "includes inline editor payload data" do
      creative = nil
      perform_enqueued_jobs do
        creative = Creative.create!(user: @user, progress: 0.42, description: "Inline Data")
      end

      builder = build_tree_builder
      nodes = builder.build([ creative ])

      payload = nodes.first[:inline_editor_payload]
      assert_equal creative.effective_description, payload[:description_raw_html]
      assert_in_delta creative.progress, payload[:progress]
      assert_nil payload[:origin_id]
      assert_nil payload[:type_icon]
      assert_nil payload[:type_icon_label]
    end

    test "rule rows and their linked shells carry the registry icon" do
      rule = Creative.create!(user: @user, progress: 0, description: "Rule", data: { "kind" => "workflow_rule" })
      shell = Creative.create!(user: @user, description: "Shell", origin: rule)

      build_tree_builder.build([ rule, shell ]).each do |node|
        payload = node[:inline_editor_payload]
        assert_equal "workflow_rule", payload[:creative_type]
        assert_equal "\u26A1", payload[:type_icon]
        assert_equal I18n.t("collavre.creatives.types.workflow_rule"), payload[:type_icon_label]
      end
    end

    test "includes cron badge details when the cron filter is active" do
      creative = Creative.create!(user: @user, progress: 0, description: "Scheduled")
      task = SolidQueue::RecurringTask.create!(
        key: "cron_#{creative.id}_#{SecureRandom.hex(4)}",
        class_name: "Collavre::CronActionJob",
        schedule: "0 9 * * *",
        static: false,
        arguments: []
      )

      nodes = build_tree_builder(params: { has_cron: "true" }).build([ creative ])

      assert_includes nodes.first.dig(:templates, :progress_html), "<cron-badge count='1'"
    ensure
      task&.destroy!
    end

    test "allows cron deletion for a writer when source content is read-only" do
      source_type = "tree_builder_read_only_source"
      Creative.register_read_only_source(source_type)
      owner = users(:two)
      creative = Creative.create!(
        user: owner,
        progress: 0,
        description: "Read-only scheduled",
        data: { "source" => { "type" => source_type } }
      )
      CreativeShare.create!(creative: creative, user: @user, shared_by: owner, permission: :write)
      task = SolidQueue::RecurringTask.create!(
        key: "cron_#{creative.id}_#{SecureRandom.hex(4)}",
        class_name: "Collavre::CronActionJob",
        schedule: "0 9 * * *",
        static: false,
        arguments: []
      )

      node = build_tree_builder(params: { has_cron: "true" }).build([ creative ]).first

      assert_equal false, node[:can_write]
      assert_includes node.dig(:templates, :progress_html), "can-delete='true'"
    ensure
      task&.destroy!
      Creative.read_only_source_types.delete(source_type) if source_type
    end

    test "linked shells inherit read-only origin capability in selectable rows" do
      source_type = "tree_builder_linked_read_only_source"
      Creative.register_read_only_source(source_type)
      source = Creative.create!(user: @user, description: "Managed source",
        data: { "source" => { "type" => source_type } })
      linked = Creative.create!(user: @user, origin: source)
      writable = Creative.create!(user: @user, description: "Writable source")
      writable_link = Creative.create!(user: @user, origin: writable)
      creatives = [ source, linked, writable, writable_link ]

      creatives.each { |creative| assert creative.has_permission?(@user, :write) }
      refute linked.read_only_source?
      assert linked.effective_origin.read_only_source?

      nodes = build_tree_builder.build(creatives).index_by { |node| node[:id] }
      assert_equal false, nodes.fetch(source.id)[:can_write]
      assert_equal false, nodes.fetch(linked.id)[:can_write]
      assert_equal true, nodes.fetch(writable.id)[:can_write]
      assert_equal true, nodes.fetch(writable_link.id)[:can_write]
    ensure
      Creative.read_only_source_types.delete(source_type)
    end

    test "collapsed nodes report children from a presence probe without loading them" do
      collapsed = Creative.create!(user: @user, description: "Collapsed")
      Creative.create!(user: @user, parent: collapsed, description: "Hidden child")
      expanded = Creative.create!(user: @user, description: "Expanded")
      child = Creative.create!(user: @user, parent: expanded, description: "Shown child")
      leaf = Creative.create!(user: @user, description: "Leaf")
      builder = Creatives::TreeBuilder.new(
        user: @user, params: ActionController::Parameters.new({}), view_context: @view_context,
        expanded_state_map: { expanded.id.to_s => true }, select_mode: false, max_level: 6
      )

      nodes = builder.build([ collapsed, expanded, leaf ]).index_by { |node| node[:id] }

      assert nodes[collapsed.id][:has_children]
      assert_not nodes[collapsed.id][:children_container][:loaded]
      assert_empty nodes[collapsed.id][:children_container][:nodes]
      assert_equal [ child.id ], nodes[expanded.id][:children_container][:nodes].pluck(:id)
      assert_not nodes[leaf.id][:has_children]
      assert_nil nodes[leaf.id][:children_container]
    end

    private

    def build_tree_builder(allowed_creative_ids: nil, params: {})
      Creatives::TreeBuilder.new(
        user: @user,
        params: ActionController::Parameters.new(params),
        view_context: @view_context,
        expanded_state_map: {},
        select_mode: false,
        max_level: 6,
        allowed_creative_ids: allowed_creative_ids
      )
    end
  end
end
