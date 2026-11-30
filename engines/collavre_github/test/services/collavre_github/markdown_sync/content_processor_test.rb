require_relative "../../../test_helper"

module CollavreGithub
  module MarkdownSync
    class ContentProcessorTest < ActiveSupport::TestCase
      setup do
        @client = Minitest::Mock.new
        @processor = ContentProcessor.new(
          client: @client, repo: "owner/repo", branch: "main", path_to_creative_map: {}
        )
      end

      test "uploads images resolved within the repository" do
        @client.expect(:file_content, "image bytes", [ "owner/repo", "docs/images/logo.png" ], ref: "main")
        @client.expect(:file_content, "root image bytes", [ "owner/repo", "logo.png" ], ref: "main")

        content, blobs = @processor.process(
          "![Local](images/logo.png) ![Root](../logo.png?raw=true#preview)", "docs/guide.md"
        )

        @client.verify
        assert_equal [ "logo.png", "logo.png" ], blobs.map(&:filename).map(&:to_s)
        assert_equal [ "image bytes", "root image bytes" ], blobs.map(&:download)
        urls = blobs.map { |blob| Rails.application.routes.url_helpers.rails_blob_path(blob, only_path: true) }
        assert_equal "![Local](#{urls.first}) ![Root](#{urls.last})", content
      end

      test "skips image paths that do not resolve to a file path within the repository" do
        content = %w[../../outside.png ../.. .. %2e%2e/%2e%2e/outside.png ?raw=true %00.png].map do |path|
          "![Image](#{path})"
        end.join("\n")
        content << "\n![Image](bad\0.png)"
        client_calls = []
        client = ->(*args, **options) { client_calls << [ args, options ] }
        github_client = Client.allocate
        processor = ContentProcessor.new(
          client: github_client, repo: "owner/repo", branch: "main", path_to_creative_map: {}
        )

        github_client.stub(:file_content, client) do
          assert_no_difference("ActiveStorage::Blob.count") do
            assert_equal [ content, [] ], processor.process(content, "docs/guide.md")
          end
        end
        assert_empty client_calls
      end
    end
  end
end
