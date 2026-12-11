require "test_helper"

# Le storie nelle pagine dell'app: «Nuova storia», form senza testo, tipo ben visibile, filtro, pubblicazione.
class StoriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.parse("2026-11-01 10:00")
    @creola = organizations(:creola)
  end

  def image(name = "sample.jpg")
    Rack::Test::UploadedFile.new(file_fixture("sample.jpg"), "image/jpeg", original_filename: name)
  end

  def create_story(**attributes)
    story = @creola.posts.create!(kind: "story", title: "Ricordiamo la festa", user: users(:michele),
                                  social_pages: [ social_pages(:facebook) ], **attributes)
    story.media.attach(io: file_fixture("sample.jpg").open, filename: "festa.jpg", content_type: "image/jpeg")
    story.reload
  end

  test "l'elenco ha «Nuova storia» accanto a «Nuovo post»" do
    get organization_posts_path(@creola)
    assert_select "a[href='#{new_organization_post_path(@creola)}']", "Nuovo post"
    assert_select "a[href=?]", new_organization_post_path(@creola, tipo: "storia"), text: /Nuova storia/
  end

  test "il form di una storia non ha il testo, e ha il tipo nascosto; quello di un post sì" do
    get new_organization_post_path(@creola, tipo: "storia")
    assert_response :success
    assert_select "h1", "Nuova storia"
    assert_select "textarea[name='post[body]']", count: 0
    assert_select "input[type=hidden][name='post[kind]'][value=story]"
    assert_select "form[data-post-kind=story]"

    get new_organization_post_path(@creola)
    assert_select "h1", "Nuovo post"
    assert_select "textarea[name='post[body]']"
    assert_select "input[type=hidden][name='post[kind]'][value=post]"
  end

  test "si crea una storia con le sue immagini, senza testo anche se ne arriva uno" do
    assert_difference "Post.count", 1 do
      post organization_posts_path(@creola), params: { post: {
        kind: "story", title: "Ricordiamo la festa", body: "testo che non deve restare",
        social_page_ids: [ "", social_pages(:facebook).id ], media: [ "", image("1.jpg"), image("2.jpg") ]
      } }
    end

    created = Post.order(:id).last
    assert created.story?
    assert_equal "", created.body
    assert_equal %w[1.jpg 2.jpg], created.ordered_media.map { |m| m.filename.to_s }
    assert_redirected_to organization_post_path(@creola, created)
    assert_equal "Storia creata.", flash[:notice]
  end

  test "un tipo sconosciuto crea un post" do
    post organization_posts_path(@creola), params: { post: { kind: "reel", title: "Strano" } }
    assert_equal "post", Post.order(:id).last.kind
  end

  test "modificando non si trasforma un post in storia né una storia in post" do
    patch organization_post_path(@creola, posts(:mensa)), params: { post: { kind: "story", title: "La nostra mensa" } }
    assert_equal "post", posts(:mensa).reload.kind

    story = create_story
    patch organization_post_path(@creola, story), params: { post: { kind: "post", title: "Ancora storia", body: "testo" } }
    assert story.reload.story?
    assert_equal [ "Ancora storia", "" ], [ story.title, story.body ]
    get edit_organization_post_path(@creola, story)
    assert_select "h1", "Modifica la storia"
    assert_select "textarea[name='post[body]']", count: 0
    assert_select "input[name='post[kind]']", count: 0
  end

  test "elenco, pagina e popup dicono chiaramente che è una storia" do
    story = create_story(publish_at: Time.zone.parse("2026-11-03 17:00"))

    get organization_posts_path(@creola)
    assert_select "##{ActionView::RecordIdentifier.dom_id(story)} .tipo-story", "Storia"
    assert_select "##{ActionView::RecordIdentifier.dom_id(posts(:mensa))} .tipo-post", "Post"
    assert_select "##{ActionView::RecordIdentifier.dom_id(story)} .riga-estratto", /Storia di 1 immagine/

    get organization_post_path(@creola, story)
    assert_select ".scheda-stato .tipo-story", "Storia"
    assert_select "h2", "Una storia"
    assert_select "button", "Programma"
    assert_select "button", "Pubblica Ora"

    get preview_organization_post_path(@creola, story)
    assert_select ".tipo-story", "Storia"
    assert_select "a.anteprima-link", /della storia/

    get organization_posts_path(@creola, vista: "calendario", mese: "2026-11")
    assert_select "a.evento-story", count: 1
  end

  test "le statistiche di una storia su Facebook avvisano che Facebook non conteggia le visualizzazioni; quelle dei post no" do
    story = create_story(publish_at: Time.zone.parse("2026-10-30 17:00"))
    story.update_columns(status: "published")

    PublicationMetric.create!(publication: story.publications.first, measured_on: Date.current, measured_at: Time.current, remote_id: "1",
                              total_views: 0, total_reach: 0, total_reactions: 2, total_shares: 0)
    get organization_post_path(@creola, story)
    assert_select ".statistiche .statistiche-avviso", /Facebook non conteggia le visualizzazioni/
    assert_select ".grafici .statistiche-avviso", /Facebook non conteggia le visualizzazioni/, "anche sotto i grafici"
    assert_select ".grafici .grafici-nota", count: 0, message: "al posto della nota sui totali"
    get preview_organization_post_path(@creola, story)
    assert_select ".statistiche .statistiche-avviso", /anche su Business Suite/

    get organization_post_path(@creola, posts(:open_day))
    assert_select ".statistiche"
    assert_select ".statistiche-avviso", count: 0
  end

  test "il filtro per tipo tiene solo i post o solo le storie" do
    story = create_story

    get organization_posts_path(@creola, q: { kind_eq: "story" })
    assert_equal [ story.title ], css_select(".riga h3").map(&:text)

    get organization_posts_path(@creola, q: { kind_eq: "post" })
    assert_not_includes css_select(".riga h3").map(&:text), story.title

    get organization_posts_path(@creola, q: { kind_eq: "reel" })
    assert_includes css_select(".riga h3").map(&:text), story.title
  end

  test "«Pubblica Ora» pubblica la storia su Facebook; «Programma» la lascia all'app, senza chiamare Facebook" do
    story = create_story(publish_at: 2.days.from_now)

    patch schedule_organization_post_path(@creola, story)
    assert story.reload.scheduled?
    assert_match "Su Facebook la pubblica l'app: a quell'ora tienila accesa.", flash[:notice]
    assert_empty @facebook.calls

    patch unpublish_organization_post_path(@creola, story)
    assert story.reload.draft?
    assert_empty @facebook.calls, "una storia in attesa dell'app sul social non c'è: niente da togliere"

    patch publish_organization_post_path(@creola, story)
    assert story.reload.published?
    assert_equal "Storia pubblicata sui social: resterà visibile per 24 ore.", flash[:notice]
    assert_equal [ "1234/photos", "1234/photo_stories" ], @facebook.paths(:post)
  end

  test "l'archivio porta il tipo, e un archivio senza tipo crea post" do
    story = create_story
    get export_organization_posts_path(@creola, q: { kind_eq: "story" })
    path = Pathname(Dir.mktmpdir).join("archivio.zip")
    path.binwrite(response.body)
    data = Zip::File.open(path.to_s) { |zip| JSON.parse(zip.read(zip.entries.map(&:name).grep(%r{/post\.json\z}).sole)) }
    assert_equal "story", data["kind"]

    story.destroy!
    post import_organization_posts_path(@creola), params: { archivio: Rack::Test::UploadedFile.new(path.to_s, "application/zip") }
    assert @creola.posts.find_by!(title: "Ricordiamo la festa").story?
  ensure
    FileUtils.rm_rf(path.dirname) if path
  end
end
