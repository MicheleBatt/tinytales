require "test_helper"

# La sincronizzazione dai social verso l'app: i post pubblicati direttamente sulla pagina Facebook arrivano nell'app.
class SocialImportTest < ActiveSupport::TestCase
  setup do
    @org = organizations(:creola)
    @org.update_column(:social_sync_since, Date.new(2026, 10, 1))
    @page = social_pages(:facebook)
    @video = Rails.root.join("tmp/social-import-test-#{Process.pid}.mp4")
    system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=blue:s=64x80:d=1", "-pix_fmt", "yuv420p", @video.to_s, exception: true)
    FacebookMedia.fetcher = lambda do |uri, path, _max|
      FileUtils.cp(uri.path.end_with?(".mp4") ? @video : file_fixture("sample.jpg"), path)
    end
    @now = Time.zone.local(2026, 12, 4, 18)
  end

  teardown do
    FacebookMedia.fetcher = nil
    FileUtils.rm_f(@video)
  end

  def photo(id) = { "media_type" => "photo", "target" => { "id" => id }, "media" => { "image" => { "src" => "https://scontent.xx.fbcdn.net/#{id}.jpg" } } }

  def item(id, message, time, attachments: [], story: nil, scheduled: false)
    base = { "id" => id, "message" => message, "attachments" => { "data" => attachments } }
    base["story"] = story if story
    scheduled ? base.merge("scheduled_publish_time" => time.to_i) : base.merge("created_time" => time.iso8601)
  end

  def facebook(published, scheduled = [])
    @facebook.respond_to_get("1234/posts", { "data" => published })
    @facebook.respond_to_get("1234/scheduled_posts", { "data" => scheduled })
    @facebook.respond_to_get("vid1", { "source" => "https://video.xx.fbcdn.net/vid1.mp4" })
  end

  def sync(at = @now) = SocialImport.refresh(@org.reload, now: at)

  test "crea i post pubblicati o programmati direttamente sul social, riconosce i propri e salta gli aggiornamenti automatici" do
    facebook([ item("1234_999", "Open Day, testo cambiato su Facebook", Time.zone.local(2026, 10, 26, 10, 51)),
               item("1234_555", "🎄✨ Festa di Natale!\nVi aspettiamo tutti.", Time.zone.local(2026, 12, 3, 20, 51),
                    attachments: [ { "subattachments" => { "data" => [ photo("p1"), photo("p2") ] } } ]),
               item("1234_222", "", Time.zone.local(2026, 12, 2, 11), attachments: [ { "media_type" => "video", "target" => { "id" => "vid1" } } ]),
               item("1234_444", "", Time.zone.local(2026, 10, 26, 11), attachments: [ photo("cover") ], story: "… ha aggiornato la sua immagine di copertina.") ],
             [ item("1234_333", "Promemoria dalla Business Suite", Time.zone.local(2026, 12, 20, 10), scheduled: true) ])

    summary = sync
    assert_equal({ created: 3, updated: 1, removed: 0, reverted: 0 }, summary.to_h)

    festa = Publication.find_by!(remote_id: "1234_555").post
    assert festa.imported?
    assert_nil festa.user
    assert_equal "Festa di Natale!", festa.title, "la prima riga, senza emoji"
    assert_equal "🎄✨ Festa di Natale!\nVi aspettiamo tutti.", festa.body
    assert festa.published?
    assert_equal Time.zone.local(2026, 12, 3, 20, 51), festa.publish_at
    assert_equal %w[facebook-p1.jpg facebook-p2.jpg], festa.ordered_media.map { |m| m.filename.to_s }
    assert_equal %w[p1 p2], festa.publications.first.remote_media_ids

    video = Publication.find_by!(remote_id: "1234_222").post
    assert_equal "Post del 2 dicembre 2026", video.title, "senza testo, la data"
    assert video.ordered_media.first.video?
    assert_equal "video", video.publications.first.remote_kind

    assert Publication.find_by!(remote_id: "1234_333").post.scheduled?
    assert_nil Publication.find_by(remote_id: "1234_444"), "il cambio di copertina non è un post"

    open_day = posts(:open_day).reload
    assert_equal "Open Day, testo cambiato su Facebook", open_day.body, "il testo modificato su Facebook arriva anche nell'app"
    assert_not open_day.imported?
    assert_equal @now, @page.reload.posts_synced_at

    posts(:open_day).update_column(:body, "Open Day,\r\ntesto")
    facebook([ item("1234_999", "Open Day,\ntesto", Time.zone.local(2026, 10, 26, 10, 51)) ])
    assert_equal 0, sync(@now + 11.minutes).updated, "a capo diversi (browser e Facebook), stesso testo: niente da aggiornare"
  end

  test "al massimo una volta ogni 10 minuti per pagina, e mai con la pagina in pausa per i limiti di Meta" do
    facebook([])
    sync
    calls = @facebook.calls.size
    sync(@now + 5.minutes)
    assert_equal calls, @facebook.calls.size

    @page.update_column(:metrics_paused_until, @now + 1.hour)
    sync(@now + 11.minutes)
    assert_equal calls, @facebook.calls.size
  end

  test "un post sparito dal social: se importato si elimina, se nato nell'app torna bozza e si ricorda quando" do
    other = item("1234_666", "Un altro post", Time.zone.local(2026, 11, 20, 10))
    facebook([ item("1234_999", posts(:open_day).body, Time.zone.local(2026, 10, 26, 10, 51)),
               item("1234_555", "Festa", Time.zone.local(2026, 12, 3, 20, 51)), other ])
    sync
    imported = Publication.find_by!(remote_id: "1234_555").post

    facebook([ other ])
    summary = sync(@now + 11.minutes)
    assert_equal 1, summary.removed
    assert_equal 1, summary.reverted
    assert_not Post.exists?(imported.id)
    open_day = posts(:open_day).reload
    assert open_day.draft?
    assert_equal @now + 11.minutes, open_day.removed_from_social_at
    assert_not open_day.publications.first.on_social?
    assert posts(:promemoria).reload.scheduled?, "i programmati dall'app non si toccano"
  end

  test "il freno di sicurezza: con una risposta vuota o una lettura incompleta non si elimina niente" do
    facebook([])
    assert_equal 0, sync.reverted
    assert posts(:open_day).reload.published?

    facebook([ item("1234_777", "Nuovo", Time.zone.local(2026, 12, 1, 9)) ])
    @facebook.fail_on(:get, %r{scheduled_posts}, "Errore di prova")
    summary = sync(@now + 11.minutes)
    assert_equal 1, summary.created, "i post nuovi arrivano comunque"
    assert_equal 0, summary.reverted
    assert posts(:open_day).reload.published?
  end
end
