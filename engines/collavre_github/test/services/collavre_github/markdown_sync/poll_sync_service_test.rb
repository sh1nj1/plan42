require_relative "../../../test_helper"

module CollavreGithub
  module MarkdownSync
    class PollSyncServiceTest < ActiveSupport::TestCase
      TreeEntry = Struct.new(:path, :sha, :type)
      API_REPO = "https://api.github.com/repos/owner/repo"
      COMMIT_SHA = "a" * 40

      class FakeClient
        attr_accessor :files, :extra_entries
        attr_reader :tree_calls, :content_calls

        def initialize(files)
          @files = files
          @extra_entries = []
          @tree_calls = 0
          @content_calls = []
        end

        def tree(_repo, _branch)
          @tree_calls += 1
          @files.keys.map { |path| TreeEntry.new(path, "sha-#{@files[path].hash}", "blob") } + extra_entries
        end

        def tree_snapshot(repo, branch)
          Client::TreeSnapshot.new(commit_sha: COMMIT_SHA, entries: tree(repo, branch), truncated: false)
        end

        def file_content(_repo, path, ref: nil)
          @content_calls << path
          @files[path]
        end

        def default_branch(_repo)
          "main"
        end
      end

      setup do
        @user = users(:one)
        account = CollavreGithub::Account.create!(
          user: @user,
          github_uid: "poll-sync",
          login: "poll-sync",
          token: "test-token"
        )
        @link = CollavreGithub::RepositoryLink.create!(
          creative: creatives(:tshirt),
          github_account: account,
          repository_full_name: "owner/repo",
          markdown_sync_enabled: true,
          sync_branch: "main"
        )
        @client = FakeClient.new(
          "README.md" => "# Readme\n",
          "docs/guide.md" => "# Guide\n"
        )
      end

      test "applies added, modified and removed Markdown files found in the branch tree" do
        import!
        @client.files["docs/guide.md"] = "# Guide\n\nupdated\n"
        @client.files["docs/new.md"] = "# New\n"
        @client.files.delete("README.md")
        readme = file_creative("README.md")
        tree_calls = @client.tree_calls

        assert poll!

        guide = file_creative("docs/guide.md")
        assert_equal "# Guide\n\nupdated\n", guide.data.dig("source", "markdown")
        assert_equal "sha-#{"# Guide\n\nupdated\n".hash}", guide.data.dig("source", "sha")
        assert_equal "# New\n", ContentCreative.find(file_creative("docs/new.md")).data["markdown_source"]
        assert readme.reload.archived_at.present?
        assert_equal tree_calls + 1, @client.tree_calls, "the fetched tree is reused for SHA lookups"
      end

      test "does nothing when every stored SHA matches the branch tree" do
        import!
        @client.content_calls.clear
        @client.extra_entries = [
          TreeEntry.new("docs", "dir-sha", "tree"),
          TreeEntry.new("image.png", "png-sha", "blob")
        ]

        assert_not poll!
        assert_empty @client.content_calls
      end

      test "a failed tree fetch archives nothing" do
        import!
        stub_request(:get, "#{API_REPO}/git/refs/heads/main").to_return(status: 503)

        assert_not poll_with_http_stubs!
        assert_nil file_creative("README.md").archived_at
      end

      test "a nonempty truncated GitHub tree does not archive or update Markdown" do
        import!
        stub_branch_tree([ tree_blob("docs/guide.md", "new-blob") ], truncated: true)

        assert_not poll_with_http_stubs!

        assert_nil file_creative("README.md").archived_at
        assert_equal "# Guide\n", file_creative("docs/guide.md").data.dig("source", "markdown")
      end

      test "a complete empty GitHub tree archives previously synced Markdown" do
        import!
        readme = file_creative("README.md")
        guide = file_creative("docs/guide.md")
        stub_branch_tree([], truncated: false)

        assert poll_with_http_stubs!

        assert readme.reload.archived_at.present?
        assert guide.reload.archived_at.present?
      end

      test "a poll reads added and changed Markdown and repository images from the resolved commit" do
        import!
        guide = "# Guide\n\n![Preview](preview.png)\n"
        png = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aNQ0AAAAASUVORK5CYII=")
        stub_branch_tree([
          tree_blob("README.md", file_creative("README.md").data.dig("source", "sha")),
          tree_blob("docs/guide.md", "guide-blob"),
          tree_blob("docs/preview.png", "png-blob"),
          tree_blob("docs/new.md", "new-blob")
        ], truncated: false)
        branch_read = stub_file("docs/guide.md", ref: "main", content: "# Advanced branch\n")
        guide_read = stub_file("docs/guide.md", ref: COMMIT_SHA, content: guide)
        new_read = stub_file("docs/new.md", ref: COMMIT_SHA, content: "# New at the resolved commit\n")
        image_read = stub_file("docs/preview.png", ref: COMMIT_SHA, content: png)

        assert poll_with_http_stubs!

        assert_equal [ "guide-blob", guide ], file_creative("docs/guide.md").data.fetch("source").values_at("sha", "markdown")
        assert_equal "new-blob", file_creative("docs/new.md").data.dig("source", "sha")
        assert_equal png, ActiveStorage::Blob.find_by!(filename: "preview.png").download
        assert_requested guide_read
        assert_requested new_read
        assert_requested image_read
        assert_not_requested branch_read
      end

      test "skips links with Markdown sync disabled or never imported" do
        assert_not poll!, "no root creative before the initial import"
        assert_equal 0, @client.tree_calls

        import!
        @link.update!(markdown_sync_enabled: false)

        assert_not poll!
        assert_equal 1, @client.tree_calls, "only the import read the tree"
      end

      test "does not add files beyond the initial import cap" do
        import!
        @client.files["docs/extra.md"] = "# Extra\n"

        with_max_files(2) { assert_not poll! }
        assert_nil IncrementalSyncService.synced_creatives_for(@link)["docs/extra.md"]
      end

      private

      def tree_blob(path, sha)
        { path: path, sha: sha, type: "blob" }
      end

      def stub_branch_tree(entries, truncated:)
        stub_json("#{API_REPO}/git/refs/heads/main", object: { sha: COMMIT_SHA })
        stub_json("#{API_REPO}/git/trees/#{COMMIT_SHA}?recursive=true", tree: entries, truncated: truncated)
      end

      def stub_file(path, ref:, content:)
        stub_json("#{API_REPO}/contents/#{path}?ref=#{ref}", encoding: "base64", content: Base64.strict_encode64(content))
      end

      def stub_json(url, body)
        stub_request(:get, url).to_return(body: body.to_json, headers: { "Content-Type" => "application/json" })
      end

      def poll_with_http_stubs!
        WebMock.disable_net_connect!
        PollSyncService.new(repository_link: @link).call
      ensure
        WebMock.allow_net_connect!
      end

      def import!
        CollavreGithub::Client.stub(:new, @client) do
          InitialImportService.new(repository_link: @link, user: @user).call
        end
        @link.reload
      end

      def poll!
        CollavreGithub::Client.stub(:new, @client) do
          PollSyncService.new(repository_link: @link).call
        end
      end

      def with_max_files(limit)
        original = InitialImportService::MAX_FILES
        silence_warnings { InitialImportService.const_set(:MAX_FILES, limit) }
        yield
      ensure
        silence_warnings { InitialImportService.const_set(:MAX_FILES, original) }
      end

      def file_creative(path)
        IncrementalSyncService.synced_creatives_for(@link)[path] ||
          Collavre::Creative.where("data -> 'source' ->> 'path' = ?", path).order(:id).last
      end
    end
  end
end
