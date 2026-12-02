require "test_helper"

# Post, musicoteca e Claude stanno dentro l'organizzazione: da un'organizzazione non si vede
# né si tocca niente di un'altra, e l'organizzazione di un post o di un brano la decide l'indirizzo, non il form.
class OrganizationsTest < ActionDispatch::IntegrationTest
  setup do
    @creola = organizations(:creola)
    @san_michele = organizations(:san_michele)
  end

  test "per un admin che non è membro di nessuna organizzazione, la pagina iniziale è l'elenco di tutte" do
    get root_path
    assert_redirected_to organizations_path
    follow_redirect!
    assert_select ".riga-organizzazione a.riga-titolo", count: 2
  end

  test "l'elenco mostra solo i post dell'organizzazione, con il suo nome e le sue pagine social nella testata" do
    get organization_posts_path(@san_michele)
    assert_response :success
    assert_select ".riga h3", count: 1, text: posts(:recita_san_michele).title
    assert_select ".marchio-sotto", text: @san_michele.name
    assert_select ".link-pagine a[href=?]", social_pages(:san_michele_facebook).url
    assert_select ".link-pagine a[href=?]", social_pages(:facebook).url, count: 0

    get organization_posts_path(@creola)
    assert_select ".riga h3", text: posts(:recita_san_michele).title, count: 0
  end

  test "un post non si apre, non si modifica e non si cancella dall'indirizzo di un'altra organizzazione" do
    post_of_other = posts(:recita_san_michele)
    get organization_posts_path(@creola) # prima una pagina normale: così il cookie dell'accesso è salvato

    get organization_post_path(@creola, post_of_other)
    assert_response :not_found
    get edit_organization_post_path(@creola, post_of_other)
    assert_response :not_found
    patch organization_post_path(@creola, post_of_other), params: { post: { title: "Rubato" } }
    assert_response :not_found
    assert_no_difference("Post.count") { delete organization_post_path(@creola, post_of_other) }
    assert_response :not_found
    assert_equal "Recita di fine anno alla San Michele", post_of_other.reload.title
  end

  test "un post nuovo appartiene all'organizzazione dell'indirizzo, e si sceglie solo fra le sue pagine social" do
    get new_organization_post_path(@san_michele)
    assert_select "input[type=checkbox][name='post[social_page_ids][]'][value=?][checked]", social_pages(:san_michele_facebook).id.to_s
    assert_select "input[type=checkbox][name='post[social_page_ids][]'][value=?]", social_pages(:facebook).id.to_s, count: 0
    assert_select "input[name='post[organization_id]']", count: 0

    assert_difference("@san_michele.posts.count") do
      post organization_posts_path(@san_michele), params: { post: {
        title: "Festa dei nonni", organization_id: @creola.id,
        social_page_ids: [ "", social_pages(:san_michele_facebook).id, social_pages(:facebook).id ]
      } }
    end
    created = Post.order(:id).last
    assert_redirected_to organization_post_path(@san_michele, created)
    assert_equal @san_michele, created.organization
    assert_equal [ social_pages(:san_michele_facebook) ], created.social_pages.to_a
  end

  test "la musicoteca è dell'organizzazione: un brano nuovo le appartiene, quelli delle altre non si vedono" do
    track = @creola.music_tracks.create!(title: "Campanelli", source_url: "https://pixabay.com/music/c-1/", license: "CC0",
                                         moods: %w[natalizia], tempo: "lento",
                                         audio: { io: file_fixture("brano.mp3").open, filename: "brano.mp3", content_type: "audio/mpeg" })

    get organization_music_tracks_path(@san_michele)
    assert_response :success
    assert_no_match "Campanelli", response.body
    get edit_organization_music_track_path(@san_michele, track)
    assert_response :not_found
    assert_no_difference("MusicTrack.count") { delete organization_music_track_path(@san_michele, track) }

    assert_difference("@san_michele.music_tracks.count") do
      post organization_music_tracks_path(@san_michele), params: { music_track: {
        title: "Marcia allegra", source_url: "https://pixabay.com/music/m-1/", license: "CC0", tempo: "vivace",
        moods: [ "", "allegra" ], organization_id: @creola.id,
        audio: Rack::Test::UploadedFile.new(file_fixture("brano.mp3"), "audio/mpeg")
      } }
    end
    assert_redirected_to organization_music_tracks_path(@san_michele)
    assert_equal @san_michele, MusicTrack.order(:id).last.organization
  end

  test "un'organizzazione che non esiste dà 404" do
    get organization_posts_path(organization_id: 0)
    assert_response :not_found
  end
end
