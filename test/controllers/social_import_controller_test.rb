require "test_helper"

# Le pagine e la sincronizzazione dei post pubblicati direttamente sui social.
class SocialImportControllerTest < ActionDispatch::IntegrationTest
  setup do
    @org = organizations(:creola)
    @org.update_column(:social_sync_since, Date.new(2026, 10, 1))
    FacebookMedia.fetcher = ->(_uri, path, _max) { FileUtils.cp(file_fixture("sample.jpg"), path) }
  end

  teardown { FacebookMedia.fetcher = nil }

  def facebook(published)
    @facebook.respond_to_get("1234/posts", { "data" => published })
    @facebook.respond_to_get("1234/scheduled_posts", { "data" => [] })
  end

  def imported_post
    post = @org.posts.create!(origin: "facebook", user: nil, title: "Festa", body: "Festa di Natale", status: :published,
                              publish_at: Time.zone.local(2026, 12, 3, 20))
    post.publications.create!(social_page: social_pages(:facebook), remote_id: "1234_555", remote_post_id: "1234_555")
    post
  end

  test "l'elenco chiede la sincronizzazione: se qualcosa cambia la pagina si ricarica e lo dice, se no niente" do
    get organization_posts_path(@org)
    assert_select "[data-controller=stats-refresh][data-stats-refresh-url-value='#{sincronizza_organization_posts_path(@org)}']"

    facebook([ { "id" => "1234_999", "message" => posts(:open_day).body, "created_time" => "2026-10-26T09:51:00+0000" },
               { "id" => "1234_555", "message" => "❄️ La magia del ghiaccio", "created_time" => "2026-12-03T19:51:00+0000" } ])
    get sincronizza_organization_posts_path(@org)
    assert_response :success
    assert_includes response.body, %(action="refresh")
    get organization_posts_path(@org)
    assert_select ".avviso", /Sincronizzazione con le pagine social: 1 post nuovo/
    assert_select ".pill-neutra", "da Facebook"

    get sincronizza_organization_posts_path(@org)
    assert_response :no_content, "entro 10 minuti non si rilegge"
  end

  test "un post importato si vede come tale, e nell'app si cambiano solo titolo e note" do
    post = imported_post
    get organization_post_path(@org, post)
    assert_select ".scheda-autore", "pubblicato direttamente su Facebook"
    assert_select ".avviso-info", /pubblicato direttamente su Facebook/
    assert_select ".azioni-post a", "Modifica titolo e note"
    assert_select ".azioni-post form", 0, "niente Spubblica né Elimina"

    get edit_organization_post_path(@org, post)
    assert_select "form input[name='post[title]']"
    assert_select "form textarea[name='post[notes]']"
    assert_select "form textarea[name='post[body]'], .assistente", 0, "niente testo modificabile né chat"

    patch organization_post_path(@org, post), params: { post: { title: "Festa di Natale 2026", notes: "Foto delle maestre", body: "Cambiato" } }
    post.reload
    assert_equal [ "Festa di Natale 2026", "Foto delle maestre", "Festa di Natale" ], [ post.title, post.notes, post.body ]
    assert_empty @facebook.calls, "il social non si tocca"

    [ -> { delete organization_post_path(@org, post) }, -> { patch unpublish_organization_post_path(@org, post) } ].each do |action|
      action.call
      assert_redirected_to organization_post_path(@org, post)
      assert_match "si modifica o si elimina da lì", flash[:alert]
    end
    assert Post.exists?(post.id)
    assert_empty @facebook.calls
  end

  test "un post dell'app eliminato da Facebook dice quando, e si può ripubblicare" do
    posts(:open_day).update_columns(status: "draft", removed_from_social_at: Time.zone.local(2026, 12, 4, 18))
    get organization_post_path(@org, posts(:open_day))
    assert_select ".pill-late", "Eliminato da Facebook"
    assert_select ".avviso-ritardo", /risultava eliminato\s+direttamente da Facebook/
    assert_select ".azioni-post form button", /Pubblica Ora/
  end

  test "il report in PDF porta prima nell'app i post pubblicati direttamente sul social" do
    PostsReport.printer = ->(_html, pdf) { File.write(pdf, "%PDF-1.4 finto") }
    PostsReport.text_of = ->(_pdf) { [] }
    facebook([ { "id" => "1234_555", "message" => "Festa", "created_time" => "2026-12-03T19:51:00+0000" } ])
    assert_difference -> { @org.posts.where(origin: "facebook").count }, 1 do
      get report_organization_posts_path(@org)
    end
  ensure
    PostsReport.printer = nil
    PostsReport.text_of = nil
  end
end
