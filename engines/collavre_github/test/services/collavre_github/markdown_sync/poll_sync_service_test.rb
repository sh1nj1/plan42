require_relative "../../../test_helper"

module CollavreGithub
  module MarkdownSync
    class PollSyncServiceTest < ActiveSupport::TestCase
      TreeEntry = Struct.new(:path, :sha, :type)

      class FakeClient
        attr_accessor :files, :extra_entries, :fail_tree
        attr_reader :tree_calls, :content_calls

        def initialize(files)
          @files = files
          @extra_entries = []
          @tree_calls = 0
          @content_calls = []
        end

        def tree(_repo, _branch)
          @tree_calls += 1
          return [] if fail_tree

          @files.keys.map { |path| TreeEntry.new(path, "sha-#{@files[path].hash}", "blob") } + extra_entries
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
        @client.fail_tree = true

        assert_not poll!
        assert_nil file_creative("README.md").archived_at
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
