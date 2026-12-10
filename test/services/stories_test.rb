require "test_helper"

# Le storie: record della tabella dei post con kind «story», senza testo, pubblicate su Facebook una parte per file.
class StoriesTest < ActiveSupport::TestCase
  NOW = Time.zone.parse("2026-11-01 10:00")

  def story(*files, status: :draft, publish_at: NOW + 1.day)
    post = organizations(:creola).posts.create!(kind: "story", title: "Ricordiamo la festa", user: users(:michele),
                                                status:, publish_at:, social_pages: [ social_pages(:facebook) ])
    files.each do |name|
      video = name.end_with?(".mp4")
      post.media.attach(io: file_fixture("sample.jpg").open, filename: name, content_type: video ? "video/mp4" : "image/jpeg",
                        identify: !video)
    end
    post.reload
  end

  def publish(post) = PostSync.new(post, now: NOW).publish!

  # Il modello

  test "i post esistenti e quelli nuovi sono post, se non si dice altro" do
    assert_equal "post", posts(:mensa).kind
    assert_equal "post", organizations(:creola).posts.new.kind
    assert_not posts(:mensa).story?
  end

  test "una storia non ha testo: quello che arriva si scarta" do
    post = organizations(:creola).posts.create!(kind: "story", title: "Storia", body: "Un testo", user: users(:michele))
    assert_equal "", post.reload.body
    assert post.story?
    assert_equal "Storia", post.kind_label
  end

  test "post o storia non cambia dopo la creazione" do
    post = posts(:mensa)
    assert_not post.update(kind: "story")
    assert_match "non si può cambiare", post.errors[:kind].first
    assert_equal "post", post.reload.kind
  end

  test "un tipo sconosciuto non si salva" do
    assert_not organizations(:creola).posts.new(kind: "reel", title: "x", user: users(:michele)).valid?
  end

  test "una storia si programma come un post: Facebook non la programma, all'ora stabilita la pubblica l'app" do
    post = story("a.jpg")
    assert post.publishable?(NOW)
    assert post.schedulable?(NOW)

    PostSync.new(post, now: NOW).schedule!
    assert post.reload.scheduled?
    assert_empty @facebook.calls, "niente sul social finché non arriva l'ora"
    assert_nil post.publications.first.remote_id
  end

  test "una storia con un video troppo lungo non si programma: l'errore arriva subito, non all'ora stabilita" do
    post = story("lungo.mp4")
    post.media.first.blob.update!(metadata: { "duration" => 75.0, "analyzed" => true })

    error = assert_raises(PostSync::Error) { PostSync.new(post.reload, now: NOW).schedule! }
    assert_match "al massimo 60 secondi", error.message
    assert post.reload.draft?
  end

  test "una storia pubblicata scade dopo 24 ore" do
    post = story("a.jpg", status: :published, publish_at: NOW - 23.hours)
    assert_not post.story_expired?(NOW)
    assert post.story_expired?(NOW + 2.hours)
    assert_not posts(:open_day).story_expired?(NOW)
  end

  # La pubblicazione su Facebook

  test "ogni immagine diventa una parte della storia, nell'ordine degli allegati" do
    post = story("1_grazie.jpg", "2_arance.jpg", "3_festa.jpg")
    publish(post)

    photos = @facebook.calls.select { |c| c.path == "1234/photos" }
    assert_equal %w[1_grazie.jpg 2_arance.jpg 3_festa.jpg], photos.map { |c| c.files["source"] }
    assert photos.all? { |c| c.params[:published] == false }
    stories = @facebook.calls.select { |c| c.path == "1234/photo_stories" }
    assert_equal %w[photo_1 photo_3 photo_5], stories.map { |c| c.params[:photo_id] }
    assert_empty @facebook.paths(:post).grep(%r{/feed\z}), "una storia non passa dal feed"

    publication = post.publications.first.reload
    assert_equal "story", publication.remote_kind
    assert_equal %w[story_2 story_4 story_6], publication.remote_media_ids
    assert_equal "story_2", publication.remote_id
    assert publication.story?
    assert_nil publication.remote_url
    assert post.reload.published?
    assert_equal NOW, post.publish_at
  end

  test "un video si apre, si carica su rupload e si pubblica come parte della storia" do
    post = story("1_foto.jpg", "2_video.mp4")
    publish(post)

    start, finish = @facebook.calls.select { |c| c.path == "1234/video_stories" }
    assert_equal "start", start.params[:upload_phase]
    assert_equal({ video_id: "vs_3", upload_phase: "finish" }, finish.params)
    upload = @facebook.calls.find { |c| c.method == :upload }
    assert_equal "https://rupload.facebook.com/video-upload/v26.0/vs_3", upload.path
    assert_equal post.videos.first.blob.byte_size, upload.params[:size]
    assert_equal upload.params[:size], upload.params[:bytes]
    assert_equal %w[story_2 story_4], post.publications.first.reload.remote_media_ids
  end

  test "una storia senza immagini né video non si pubblica" do
    error = assert_raises(PostSync::Error) { publish(story) }
    assert_match "non ha immagini né video", error.message
    assert_empty @facebook.calls
  end

  test "un video più lungo di 60 secondi non si pubblica in una storia" do
    post = story("lungo.mp4")
    post.videos.first.blob.update!(metadata: { "duration" => 75.2, "analyzed" => true })

    error = assert_raises(PostSync::Error) { publish(post.reload) }
    assert_match "dura 75 secondi", error.message
    assert_empty @facebook.calls
  end

  test "se una parte non esce, quelle già pubblicate si tolgono e la storia resta bozza" do
    post = story("1.jpg", "2.jpg")
    calls = 0
    @facebook.define_singleton_method(:post) do |path, params = {}, files: {}, video: false|
      raise FacebookGraph::Error.new("Facebook: errore di prova") if path.end_with?("/photo_stories") && (calls += 1) == 2

      super(path, params, files:, video:)
    end

    error = assert_raises(PostSync::Error) { publish(post) }
    assert_match "errore di prova", error.message
    assert_equal [ "story_2" ], @facebook.paths(:delete)
    assert post.reload.draft?
    assert_nil post.publications.first.reload.remote_id
  end

  test "spubblicare una storia ne toglie tutte le parti" do
    post = story("1.jpg", "2.jpg")
    publish(post)
    PostSync.new(post.reload, now: NOW + 1.hour).unpublish!

    assert_equal %w[story_2 story_4], @facebook.paths(:delete)
    assert post.reload.draft?
  end

  test "una storia già scaduta torna bozza senza chiamare Facebook" do
    post = story("1.jpg")
    publish(post)
    travel_to NOW + 2.days do
      calls = @facebook.calls.size
      PostSync.new(post.reload, now: Time.current).unpublish!
      assert_equal calls, @facebook.calls.size
      assert post.reload.draft?
    end
  end

  test "una storia pubblicata non si modifica sul social: avvisa se cambiano i file" do
    post = story("1.jpg")
    publish(post)
    calls = @facebook.calls.size

    post.reload.update!(title: "Titolo nuovo")
    assert_empty PostSync.new(post, now: NOW).update!

    post.media.attach(io: file_fixture("sample.jpg").open, filename: "2.jpg", content_type: "image/jpeg")
    warnings = PostSync.new(post.reload, now: NOW).update!
    assert_match "non si può modificare", warnings.first
    assert_equal calls, @facebook.calls.size, "nessuna chiamata a Facebook"
  end

  # Le statistiche

  test "le statistiche di una storia sommano le parti; le persone raggiunte sono quelle della parte più vista" do
    post = story("1.jpg", "2.jpg")
    publish(post)
    insights = ->(views, reach, reactions, shares) {
      { "data" => [ { "name" => "story_media_view", "values" => [ { "value" => views } ] },
                    { "name" => "story_total_media_view_unique", "values" => [ { "value" => reach } ] },
                    { "name" => "pages_fb_story_thread_lightweight_reactions", "values" => [ { "value" => reactions } ] },
                    { "name" => "pages_fb_story_shares", "values" => [ { "value" => shares } ] },
                    { "name" => "pages_fb_story_replies", "values" => [ { "value" => 1 } ] } ] }
    }
    @facebook.respond_to_batch(%r{\Astory_2/insights\z}, insights.(40, 30, 2, 1))
    @facebook.respond_to_batch(%r{\Astory_4/insights\z}, insights.(25, 22, 1, 0))

    assert_equal 1, PostMetrics.refresh(post.reload.publications, now: NOW + 1.hour)
    assert_equal [ %w[story_2/insights story_4/insights] ], @facebook.batches.last(1)
    metric = post.publications.first.metrics.sole
    assert_equal [ 65, 30, 3, 1 ], [ metric.total_views, metric.total_reach, metric.total_reactions, metric.total_shares ]
  end

  test "senza le statistiche di tutte le parti non si salva una lettura a metà" do
    post = story("1.jpg", "2.jpg")
    publish(post)
    @facebook.respond_to_batch(%r{\Astory_2/insights\z}, { "data" => [ { "name" => "story_media_view", "values" => [ { "value" => 4 } ] },
                                                                      { "name" => "story_total_media_view_unique", "values" => [ { "value" => 3 } ] } ] })

    assert_equal 0, PostMetrics.refresh(post.reload.publications, now: NOW + 1.hour)
    assert_empty post.publications.first.metrics
  end

  # La sincronizzazione dei post della pagina

  test "la sincronizzazione con il feed non scambia una storia per un post eliminato" do
    post = story("1.jpg")
    publish(post)
    @facebook.respond_to_get("1234/feed", { "data" => [ { "id" => "1234_999", "message" => "Vieni a conoscerci sabato 21 novembre!",
                                                          "created_time" => "2026-10-26T09:51:00+0000" } ] })

    SocialImport.refresh(organizations(:creola), now: NOW + 1.hour)
    assert post.reload.published?
    assert_nil post.removed_from_social_at
    assert_equal "story_2", post.publications.first.remote_id
  end
end
