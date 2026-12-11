require_relative "test_helper"

module CollavreTranslation
  class PublicTranslationsTest < ActionDispatch::IntegrationTest
    include TranslationQueueTestHelper

    setup do
      use_translation_test_queue
      Collavre::SystemSetting.where(key: "creatives_login_required").destroy_all
      CollavreTranslation.model = "test-model"
      @author = users(:one)
      @author.update!(locale: "en", auto_translation_enabled: true)
      @creative = Collavre::Creative.create!(user: @author, description: "A public English document title.")
      Collavre::CreativeSharesCache.create!(creative: @creative, user: nil, permission: :read)
      comment_author = users(:two)
      comment_author.update!(auto_translation_enabled: true)
      @comment = @creative.comments.create!(user: comment_author, content: "A public English comment for translation.")
      @creative_url = "/translation/creatives/#{@creative.id}/translation"
      @comment_url = "/translation/comments/#{@comment.id}/translation"
    end

    teardown do
      restore_translation_queue
      CollavreTranslation.model = nil
    end

    test "anonymous readers use browser language and lang overrides for both content types" do
      [ [ @creative_url, @creative ], [ @comment_url, @comment ] ].each do |url, source|
        assert_no_difference "Translation.count" do
          get url, headers: { "Accept-Language" => "ko-KR" }
          assert_response :success
        end
        post url, headers: { "Accept-Language" => "ko-KR" }
        assert_response :success
        assert Translation.find_by(translatable: source, target_locale: "ko")
        post url, params: { lang: "en-US" }, headers: { "Accept-Language" => "ko-KR" }
        assert_response :success
        assert Translation.find_by(translatable: source, target_locale: "en")
        post url, params: { lang: "fr" }
        assert_response :unprocessable_entity
      end
    end

    test "global login policy blocks anonymous translation reads and requests before loading resources" do
      Collavre::SystemSetting.create!(key: "creatives_login_required", value: "true")
      [ @creative_url, @comment_url, "/translation/creatives/0/translation", "/translation/comments/0/translation" ].each do |url|
        [ :get, :post ].each do |method|
          assert_no_difference "Translation.count" do
            assert_no_enqueued_jobs only: TranslateJob do
              public_send(method, url, params: { lang: "ko" }, xhr: true)
              assert_response :unauthorized
              assert_empty response.body
            end
          end
        end
      end
      get @creative_url
      assert_redirected_to Collavre::Engine.routes.url_helpers.new_session_path
    end

    test "global login policy permits authenticated readers of public translations" do
      Collavre::SystemSetting.create!(key: "creatives_login_required", value: "true")
      reader = users(:three)
      reader.update!(auto_translation_enabled: true)
      sign_in_as reader, password: "password"
      [ @creative_url, @comment_url ].each do |url|
        [ :get, :post ].each do |method|
          public_send(method, url, params: { lang: "ko" }, xhr: true)
          assert_response :success
        end
      end
    end

    test "public content follows each author setting when the reader enables translation" do
      reader = users(:three)
      reader.update!(locale: "ko", auto_translation_enabled: true)
      sign_in_as reader, password: "password"
      [ @creative_url, @comment_url ].each do |url|
        post url
        assert_response :success
      end
      @author.update!(auto_translation_enabled: false)
      [ :get, :post ].each do |method|
        public_send(method, @creative_url)
        assert_response :forbidden
        public_send(method, @comment_url)
        assert_response :success
      end
      @comment.user.update!(auto_translation_enabled: false)
      assert_no_enqueued_jobs only: TranslateJob do
        get @comment_url
        assert_response :forbidden
        post @comment_url
        assert_response :forbidden
      end
      assert reader.reload.auto_translation_enabled?
    end

    test "signed-in readers who opt out cannot load or request public comment translations" do
      Translation.request!(@comment, "ko").update!(status: "completed", content: "Cached")
      reader = users(:three)
      reader.update!(locale: "ko", auto_translation_enabled: false)
      sign_in_as reader, password: "password"

      assert_no_enqueued_jobs only: TranslateJob do
        get @comment_url
        assert_response :forbidden
        post @comment_url
        assert_response :forbidden
      end
    end

    test "public page mounts translation for anonymous and disabled readers" do
      get "/creatives", params: { id: @creative.id, lang: "ko" }
      assert_response :success
      assert_select '[data-controller="creative-translations"]', count: 1
      users(:three).update!(auto_translation_enabled: false)
      sign_in_as users(:three), password: "password"
      get "/creatives", params: { id: @creative.id }
      assert_response :success
      assert_select '[data-controller="creative-translations"]', count: 1
      assert_select '[data-controller="comment-translation-reader"]', count: 1
    end

    test "disabled readers mount translation for root and search lists" do
      reader = users(:three)
      reader.update!(locale: "ko", auto_translation_enabled: false)
      sign_in_as reader, password: "password"
      [ {}, { search: "public English document" } ].each do |params|
        get "/creatives", params: params
        assert_response :success
        assert_select '[data-controller="creative-translations"]', count: 1
        assert_select '[data-controller="comment-translation-reader"]', count: 1
      end
      get "/creatives.json", params: { search: "public English document", simple: true }
      assert_response :success
      assert_includes response.parsed_body.map { |row| row["id"] }, @creative.id
      post @creative_url
      assert_response :success
      assert Translation.for_creative(@creative, "ko")
    end

    test "disabled reader mounts translation for public child under private parent" do
      reader = users(:three)
      reader.update!(auto_translation_enabled: false)
      parent = Collavre::Creative.create!(user: reader, description: "Private parent")
      @creative.update!(parent: parent)
      refute parent.has_permission?(nil, :read)
      assert @creative.has_permission?(nil, :read)
      sign_in_as reader, password: "password"
      get "/creatives", params: { id: parent.id }
      assert_response :success
      assert_select '[data-controller="creative-translations"]', count: 1
      assert_select '[data-controller="comment-translation-reader"]', count: 1
    end

    test "shared comment markup gates lookups without a reader" do
      render = -> { Collavre::CommentsController.render(partial: "collavre/comments/comment", locals: { comment: @comment.reload }) }
      Collavre::Current.set(user: nil) do
        html = render.call
        assert_includes html, "data-comment-translation-template"
        refute_includes html, "data-comment-translation-reader-gated"

        users(:two).update!(auto_translation_enabled: false)
        refute_includes render.call, "data-comment-translation-template"

        @comment.update!(private: true)
        assert_includes render.call, "data-comment-translation-template data-comment-translation-reader-gated"

        @comment.update!(private: false)
        Collavre::CreativeSharesCache.where(creative: @creative, user: nil).destroy_all
        assert_includes render.call, "data-comment-translation-template data-comment-translation-reader-gated"
      end
    end

    test "reader page exposes the reader preference to gated templates" do
      get "/creatives", params: { id: @creative.id }
      follow_redirect! if response.redirect?
      assert_select '[data-comment-translation-reader-enabled-value="false"][data-comment-translation-reader-public-only-value="true"]', count: 1
      reader = users(:three)
      [ true, false ].each do |enabled|
        reader.update!(auto_translation_enabled: enabled)
        sign_in_as reader, password: "password"
        get "/creatives", params: { id: @creative.id }
        follow_redirect! if response.redirect?
        assert_select "[data-comment-translation-reader-enabled-value=\"#{enabled}\"][data-comment-translation-reader-public-only-value=\"false\"]", count: 1
      end
    end

    test "disabled engine does not mount reader controllers" do
      CollavreTranslation.model = ""
      get "/creatives", params: { id: @creative.id }
      follow_redirect! if response.redirect?
      assert_response :success
      assert_select '[data-controller="creative-translations"]', count: 0
      assert_select '[data-controller="comment-translation-reader"]', count: 0
    end

    test "private comments and explicit reader denials remain inaccessible" do
      @comment.update!(private: true)
      reader = users(:three)
      Collavre::CreativeSharesCache.create!(creative: @creative, user: reader, permission: :no_access)
      sign_in_as reader, password: "password"
      [ @creative_url, @comment_url ].each do |url|
        assert_no_enqueued_jobs only: TranslateJob do
          post url
          assert_includes [ 403, 404 ], response.status
        end
      end
    end

    test "public system content without an author does not enable translation" do
      comment = Collavre::Comment.new(creative: @creative, user: nil, content: "System notice")
      refute ContentTranslationPolicy.enabled?(comment, @author)
    end

    test "anonymous readers cannot translate private comments" do
      @comment.update!(private: true)
      [ :get, :post ].each do |method|
        public_send(method, @comment_url)
        assert_response :not_found
      end
    end

    test "lang overrides signed in locale without changing the profile" do
      sign_in_as @author, password: "password"
      post @creative_url, params: { lang: "ko" }
      assert_response :success
      assert Translation.for_creative(@creative, "ko")
      assert_equal "en", @author.reload.locale
    end
  end
end
