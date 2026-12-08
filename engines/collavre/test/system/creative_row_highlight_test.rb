require_relative "../application_system_test_case"

class CreativeRowHighlightTest < ApplicationSystemTestCase
  test "inactive title rows keep transparent backgrounds on hover and when archived" do
    visit "/session/new"
    page.execute_script(<<~JS)
      const fixture = document.createElement('creative-tree-row');
      fixture.id = 'inactive-title-fixture';
      fixture.isTitle = true;
      fixture.style.cssText = 'position: fixed; top: 100px; left: 100px; width: 400px; z-index: 99999';
      document.body.appendChild(fixture);
    JS
    row = find("#inactive-title-fixture .creative-row")

    %w[light-mode dark-mode].each do |theme|
      page.execute_script("document.body.classList.remove('light-mode', 'dark-mode'); document.body.classList.add(arguments[0])", theme)
      [ false, true ].each do |archived|
        page.execute_script("document.querySelector('#inactive-title-fixture').toggleAttribute('archived', arguments[0])", archived)
        [ false, true ].each do |hovered|
          hovered ? row.hover : find("body").hover
          assert_equal "rgba(0, 0, 0, 0)", page.evaluate_script("getComputedStyle(document.querySelector('#inactive-title-fixture .creative-row')).backgroundColor")
        end
      end
    end
  end

  [ false, true ].each do |title|
    test "chat highlight uses a tint without an inset shadow or changing #{title ? 'title' : 'regular'} row geometry" do
      visit "/session/new"
      page.execute_script(<<~JS)
        const fixture = document.createElement('creative-tree-row');
        fixture.id = 'highlight-fixture';
        fixture.isTitle = #{title};
        fixture.style.cssText = '--color-active: rgb(100, 150, 200); position: fixed; top: 100px; left: 100px; width: 400px; z-index: 99999';
        document.body.appendChild(fixture);
      JS
      row = find("#highlight-fixture .creative-row")
      before = row.rect
      page.execute_script("document.querySelector('#highlight-fixture').classList.add('chat-active')")

      styles = page.evaluate_script(<<~JS)
        (() => {
          const style = getComputedStyle(document.querySelector('#highlight-fixture .creative-row'));
          return { border: style.borderLeftWidth, shadow: style.boxShadow, background: style.backgroundColor };
        })()
      JS
      assert_equal "0px", styles.fetch("border")
      assert_equal "none", styles.fetch("shadow")
      assert_match(/0\.06\)/, styles.fetch("background"))
      assert_equal before, row.rect

      %w[light-mode dark-mode].each do |theme|
        page.execute_script("document.body.classList.remove('light-mode', 'dark-mode'); document.body.classList.add(arguments[0])", theme)
        assert_equal styles.fetch("shadow"), page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).boxShadow")
      end

      row.hover
      assert_equal styles.fetch("background"), page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).backgroundColor")
      assert_equal "0px", page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).borderRadius")
      assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).boxShadow")

      %w[light-mode dark-mode].each do |theme|
        page.execute_script("document.body.classList.remove('light-mode', 'dark-mode'); document.body.classList.add(arguments[0])", theme)
        page.execute_script("document.querySelector('#highlight-fixture .creative-row').classList.remove('selected')")
        page.execute_script("document.querySelector('#highlight-fixture').classList.add('quote-source-selected')")
        assert_equal "rgba(0, 0, 0, 0)", page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).backgroundColor")
        assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).boxShadow")
        page.execute_script("document.querySelector('#highlight-fixture').classList.remove('quote-source-selected')")
        page.execute_script("document.querySelector('#highlight-fixture .creative-row').classList.add('selected')")
        [ true, false ].each do |hovered|
          hovered ? row.hover : find("body").hover
          expected = page.evaluate_script(<<~JS)
            (() => {
              const probe = document.createElement('div');
              probe.style.backgroundColor = 'var(--border-drag-over)';
              document.body.appendChild(probe);
              const color = getComputedStyle(probe).backgroundColor;
              probe.remove();
              return color;
            })()
          JS
          assert_equal expected, page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).backgroundColor")
          assert_equal "0px", page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).borderRadius")
          assert_equal styles.fetch("shadow"), page.evaluate_script("getComputedStyle(document.querySelector('#highlight-fixture .creative-row')).boxShadow")
        end
      end
    end
  end
end
