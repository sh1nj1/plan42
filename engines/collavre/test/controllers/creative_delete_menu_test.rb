require "test_helper"

class CreativeDeleteMenuTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @user.update!(creative_workspace_enabled: true)
    sign_in_as(@user, password: "password")
    @parent = Creative.create!(user: @user, description: "Delete menu parent")
    @creative = Creative.create!(user: @user, parent: @parent, description: "Delete menu target")
    @child = Creative.create!(user: @user, parent: @creative, description: "Child")
  end

  test "menu targets the current creative with localized confirmation in full and frame views" do
    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
        get creatives_path(id: @creative.id), headers: headers

        assert_response :success
        assert_select "#inline-delete[data-remove-link-label=?][data-remove-link-confirm=?]",
          I18n.t("collavre.creatives.index.remove_link", locale: locale),
          I18n.t("collavre.creatives.index.are_you_sure_remove_link", locale: locale)
        # Deleting renders the parent into the center frame, so the sidebar tree
        # is not reloaded and only drops the deleted node.
        assert_select "#creative-overflow-menu form[action=?][data-turbo-frame='creative-workspace-content']" \
                      "[data-turbo-action='advance']", creative_path(@creative) do
          assert_select "[name='_method'][value='delete']"
          assert_select "[name='delete_with_children'][value='true']"
          assert_select "#delete-current-creative-btn", text: I18n.t("collavre.creatives.index.delete", locale: locale)
        end
        assert_select "#creative-overflow-menu form[data-turbo-confirm=?]",
          I18n.t("collavre.creatives.index.are_you_sure_delete_with_children", locale: locale)
      end
    end
  end

  test "menu replaces the whole page outside the workspace" do
    @user.update!(creative_workspace_enabled: false)

    get creatives_path(id: @creative.id)

    assert_response :success
    assert_select "#creative-overflow-menu form[action=?][data-turbo-frame='_top']", creative_path(@creative)
    assert_select "#creative-overflow-menu form[data-turbo-confirm=?]",
      I18n.t("collavre.creatives.index.are_you_sure_delete_with_children")
  end

  test "workspace deletion submitted into the center frame renders the parent there" do
    delete creative_path(@creative), params: { delete_with_children: true },
      headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(@creative.id)
    assert_not Creative.exists?(@child.id)

    follow_redirect! headers: { "Turbo-Frame" => "creative-workspace-content" }
    assert_response :success
    assert_select "turbo-frame#creative-workspace-content [data-workspace-navigation-state][data-creative-id=?]",
      @parent.id.to_s
    # The confirmed delete tells the sidebar exactly which nodes went away, once.
    assert_select "turbo-frame#creative-workspace-content > template[data-destroyed-creative-ids=?]",
      [ @creative.id, @child.id ].join(",")
    get creatives_path(id: @parent.id), headers: { "Turbo-Frame" => "creative-workspace-content" }
    assert_select "template[data-destroyed-creative-ids]", count: 0
  end

  test "deleting an origin reports the links elsewhere in the tree that went with it" do
    other_parent = Creative.create!(user: @user, description: "Other branch")
    link = Creative.create!(user: @user, parent: other_parent, origin: @creative)

    delete creative_path(@creative), params: { delete_with_children: true }

    assert_equal [ @creative.id, @child.id, link.id ].sort, flash[:destroyed_creative_ids].split(",").map(&:to_i).sort
    assert_not Creative.exists?(link.id)
  end

  test "a refused delete reports nothing as destroyed" do
    shared = Creative.create!(user: users(:two), description: "Shared")
    CreativeShare.create!(creative: shared, user: @user, permission: :read)

    delete creative_path(shared), headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_redirected_to creative_path(shared)
    assert_nil flash[:destroyed_creative_ids]
    delete creative_path(shared), headers: { "Accept" => "application/json" }
    assert_nil response.headers["X-Destroyed-Creative-Ids"]
  end

  test "non workspace pages do not render the destroyed marker" do
    @user.update!(creative_workspace_enabled: false)
    delete creative_path(@creative), params: { delete_with_children: true }
    follow_redirect!
    assert_select "template[data-destroyed-creative-ids]", count: 0
  end

  test "menu is hidden at root and for missing or inaccessible creatives" do
    private_creative = Creative.create!(user: users(:two), description: "Private")
    [ nil, private_creative.id, Creative.maximum(:id) + 1000 ].each do |id|
      get creatives_path(id: id)
      assert_response :success
      assert_select "#delete-current-creative-btn", count: 0
    end
  end

  test "non admin shares cannot see the menu or delete the creative" do
    %w[read feedback write].each do |permission|
      shared = Creative.create!(user: users(:two), description: "Shared")
      CreativeShare.create!(creative: shared, user: @user, permission: permission)
      get creatives_path(id: shared.id)
      assert_response :success
      assert_select "#delete-current-creative-btn", count: 0
      assert_no_difference "Creative.count" do
        delete creative_path(shared)
      end
      assert_redirected_to creative_path(shared)
    end
  end

  test "HTML deletion preserves children and redirects to the parent" do
    delete creative_path(@creative), headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

    assert_response :see_other
    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(@creative.id)
    assert_equal @parent, @child.reload.parent
  end

  test "menu deletion removes the creative and all its descendants" do
    grandchild = Creative.create!(user: @user, parent: @child, description: "Grandchild")

    delete creative_path(@creative), params: { delete_with_children: true },
      headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

    assert_response :see_other
    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(@creative.id)
    assert_not Creative.exists?(@child.id)
    assert_not Creative.exists?(grandchild.id)
    assert Creative.exists?(@parent.id)
  end

  test "menu deletion of a linked creative keeps the origin and its children" do
    link = Creative.create!(user: @user, parent: @parent, origin: @creative)

    delete creative_path(link), params: { delete_with_children: true }

    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(link.id)
    assert Creative.exists?(@creative.id)
    assert Creative.exists?(@child.id)
  end

  test "owned public read links show localized removal in full and frame menus" do
    origin = Creative.create!(user: users(:two), description: "Public origin")
    CreativeShare.create!(creative: origin, permission: :read)
    link = Creative.create!(user: @user, parent: @parent, origin: origin)
    assert_not link.has_permission?(@user, :write)

    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
        get creatives_path(id: link.id), headers: headers
        assert_response :success
        assert_select "#inline-delete[data-remove-link-label=?][data-remove-link-confirm=?]",
          I18n.t("collavre.creatives.index.remove_link", locale: locale),
          I18n.t("collavre.creatives.index.are_you_sure_remove_link", locale: locale)
        assert_select "#creative-overflow-menu form[action=?][data-turbo-confirm=?]", creative_path(link),
          I18n.t("collavre.creatives.index.are_you_sure_remove_link", locale: locale) do
          assert_select "#delete-current-creative-btn", text: I18n.t("collavre.creatives.index.remove_link", locale: locale)
        end
      end
    end
  end

  test "owned links can be removed with either deletion option without affecting the origin tree or other links" do
    origin = Creative.create!(user: users(:two), description: "Public origin")
    child = Creative.create!(user: users(:two), parent: origin, description: "Origin child")
    CreativeShare.create!(creative: origin, permission: :read)
    other_link = Creative.create!(user: users(:two), origin: origin)

    [ nil, true ].each do |recursive|
      link = Creative.create!(user: @user, parent: @parent, origin: origin)
      downstream = Creative.create!(user: users(:two), origin: link)
      delete creative_path(link), params: { delete_with_children: recursive }, headers: { "Accept" => "application/json" }
      assert_response :no_content
      assert_not Creative.exists?(link.id)
      assert Creative.exists?(origin.id)
      assert_equal origin.id, child.reload.parent_id
      assert Creative.exists?(other_link.id)
      assert_equal origin.id, downstream.reload.origin_id
      assert_equal users(:two).id, downstream.user_id
      assert downstream.has_permission?(@user, :read)
      assert_not downstream.destroyable_by?(@user)
    end

    [ origin, other_link ].each do |target|
      assert_no_difference "Creative.count" do
        delete creative_path(target), params: { delete_with_children: true }
      end
      assert_redirected_to creative_path(target)
    end
    get creatives_path(id: other_link.id)
    assert_select "#delete-current-creative-btn", count: 0
  end

  test "owned link removal remains available after origin sharing is revoked" do
    origin = Creative.create!(user: users(:two), description: "Private origin")
    link = Creative.create!(user: @user, parent: @parent, origin: origin)
    assert_not link.has_permission?(@user, :read)

    delete creative_path(link)

    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(link.id)
    assert Creative.exists?(origin.id)
  end

  test "revoked root links expose removal without disclosing origin content in full and frame views" do
    origin = Creative.create!(user: users(:two), description: "Secret revoked origin")
    child = Creative.create!(user: users(:two), parent: origin, description: "Secret revoked child")
    link = Creative.create!(user: @user, origin: origin)
    other_link = Creative.create!(user: users(:two), origin: origin)
    assert_not link.has_permission?(@user, :read)

    %w[en ko].each do |locale|
      @user.update!(locale: locale)
      [ {}, { "Turbo-Frame" => "creative-workspace-content" } ].each do |headers|
        get creatives_path(id: link.id), headers: headers
        assert_response :success
        assert_select "#creative-overflow-menu form[action=?][data-turbo-confirm=?]", creative_path(link),
          I18n.t("collavre.creatives.index.are_you_sure_remove_link", locale: locale) do
          assert_select "#delete-current-creative-btn", text: I18n.t("collavre.creatives.index.remove_link", locale: locale)
        end
        assert_not_includes response.body, origin.description
        assert_not_includes response.body, child.description
        assert_select "#share-creative-btn", count: 0
        get creatives_path(id: other_link.id), headers: headers
        assert_select "#delete-current-creative-btn", count: 0
      end
    end

    delete creative_path(link), params: { delete_with_children: true }
    assert_redirected_to creatives_path
    assert_not Creative.exists?(link.id)
    assert Creative.exists?(origin.id)
    assert Creative.exists?(child.id)
    assert Creative.exists?(other_link.id)
  end

  test "nested admin deletion redirects to root when the parent is private" do
    parent = Creative.create!(user: users(:two), description: "Private parent")
    target = Creative.create!(user: users(:two), parent: parent, description: "Shared target")
    CreativeShare.create!(creative: target, user: @user, permission: :admin)
    assert target.has_permission?(@user, :admin)
    assert_not parent.has_permission?(@user, :read)

    delete creative_path(target), headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

    assert_response :see_other
    assert_redirected_to creatives_path
    assert_not Creative.exists?(target.id)
    follow_redirect!
    assert_response :success
  end

  test "nested admin deletion redirects to a parent with read permission" do
    parent = Creative.create!(user: users(:two), description: "Readable parent")
    target = Creative.create!(user: users(:two), parent: parent, description: "Shared target")
    CreativeShare.create!(creative: parent, user: @user, permission: :read)
    CreativeShare.create!(creative: target, user: @user, permission: :admin)
    assert target.has_permission?(@user, :admin)
    assert parent.has_permission?(@user, :read)

    delete creative_path(target)

    assert_response :see_other
    assert_redirected_to creatives_path(id: parent.id)
    assert_not Creative.exists?(target.id)
  end

  test "root deletion redirects to the root list" do
    delete creative_path(@parent)

    assert_response :see_other
    assert_redirected_to creatives_path
    assert_nil @creative.reload.parent_id
  end

  test "JSON deletion retains the no content response" do
    delete creative_path(@creative), headers: { "Accept" => "application/json" }

    assert_response :no_content
    assert_nil response.headers["Location"]
    assert_equal @creative.id.to_s, response.headers["X-Destroyed-Creative-Ids"]
    assert_not Creative.exists?(@creative.id)
    assert_equal @parent, @child.reload.parent
  end

  test "deleting a linked creative leaves its origin intact" do
    link = Creative.create!(user: @user, parent: @parent, origin: @creative)
    delete creative_path(link)

    assert_redirected_to creatives_path(id: @parent.id)
    assert_not Creative.exists?(link.id)
    assert Creative.exists?(@creative.id)
  end

  test "a delete too large for the cookie flash asks the sidebar to refetch" do
    limit = Collavre::CreativeDestroyable::FLASHED_DESTROYED_IDS_LIMIT
    (limit + 1).times { |i| Creative.create!(user: @user, parent: @creative, description: "Bulk #{i}") }

    delete creative_path(@creative), params: { delete_with_children: true },
                                     headers: { "Turbo-Frame" => "creative-workspace-content" }

    assert_equal "refresh", flash[:destroyed_creative_ids]
    follow_redirect! headers: { "Turbo-Frame" => "creative-workspace-content" }
    assert_select "template[data-destroyed-creative-ids='refresh']"
  end
end
