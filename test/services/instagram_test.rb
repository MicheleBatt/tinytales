require "test_helper"

# Instagram: pubblicazione (post, caroselli, reel, storie), programmazione fatta dall'app, modifiche solo nell'app,
# statistiche dei post e dell'account, importazione dei post pubblicati direttamente su Instagram.
class InstagramTest < ActiveSupport::TestCase
  NOW = Time.zone.parse("2026-11-01 10:00")

  setup do
    SocialPublishers::Instagram.videos_enabled = true # i video sono provati qui; quando si accendono: test più sotto
    @instagram = social_pages(:instagram)
    @instagram.update!(external_id: "1784", access_token: "token-di-prova")
  end

  def make(*files, kind: "post", body: "Ciao a tutti", pages: [ @instagram ], status: :draft, publish_at: NOW + 1.day)
    post = organizations(:creola).posts.create!(kind:, title: "Festa", body:, user: users(:michele), status:, publish_at:,
                                                social_pages: pages)
    files.each do |name|
      video = name.end_with?(".mp4")
      post.media.attach(io: file_fixture("sample.jpg").open, filename: name, content_type: video ? "video/mp4" : "image/jpeg",
                        identify: !video)
    end
    post.reload
  end

  teardown { SocialPublishers::Instagram.videos_enabled = nil }

  def publication(post, page = @instagram) = post.publications.find_by!(social_page: page).reload
  def media_calls = @facebook.calls.select { |c| c.method == :post && c.path == "1784/media" }

  # Pubblicazione

  test "una foto: caricata non pubblicata sulla pagina Facebook, passata a Instagram, pubblicata, poi la foto si toglie" do
    post = make("festa.png")
    PostSync.new(post, now: NOW).publish!

    host = @facebook.calls.find { |c| c.path == "1234/photos" }
    assert_equal false, host.params[:published]
    assert_equal "festa.jpg", host.files["source"], "a Instagram arriva sempre un JPEG"
    container = media_calls.sole
    assert_equal "https://scontent.fbcdn.net/photo_1.jpg", container.params[:image_url], "l'indirizzo alla risoluzione più alta"
    assert_equal "Ciao a tutti", container.params[:caption]
    assert_equal [ "1784/media_publish" ], @facebook.paths(:post).grep(/media_publish/)
    assert_includes @facebook.paths(:delete), "photo_1", "la foto d'appoggio su Facebook non resta"

    pub = publication(post)
    assert_equal "igm_3", pub.remote_id
    assert_equal "feed", pub.remote_kind
    assert_equal "https://www.instagram.com/p/igm_3/", pub.remote_url
    assert post.reload.published?
  end

  test "più file fanno un carosello, con il testo una volta sola e i video caricati direttamente" do
    post = make("1.jpg", "2.mp4", "3.jpg")
    PostSync.new(post, now: NOW).publish!

    children = media_calls.first(3)
    assert children.all? { |c| c.params[:is_carousel_item] }
    assert children.none? { |c| c.params.key?(:caption) }
    assert_equal "VIDEO", children[1].params[:media_type]
    assert_equal "resumable", children[1].params[:upload_type]
    assert_equal [ "https://rupload.facebook.com/ig-api-upload/v26.0/ctr_3" ], @facebook.calls.select { |c| c.method == :upload }.map(&:path)

    carousel = media_calls.last
    assert_equal "CAROUSEL", carousel.params[:media_type]
    assert_equal "ctr_2,ctr_3,ctr_5", carousel.params[:children]
    assert_equal "Ciao a tutti", carousel.params[:caption]
    assert_equal "carousel", publication(post).remote_kind
  end

  test "un video da solo esce come reel" do
    post = make("festa.mp4")
    PostSync.new(post, now: NOW).publish!
    assert_equal "REELS", media_calls.sole.params[:media_type]
    assert_equal "reel", publication(post).remote_kind
  end

  test "a Instagram va una copia leggera del video, fatta una volta sola anche se si riprova; l'originale resta nell'app" do
    post = make
    Dir.mktmpdir do |dir|
      source = SampleVideos.make(Pathname(dir).join("festa.mp4"), heavy: true)
      post.media.attach(io: File.open(source), filename: "festa.mp4", content_type: "video/mp4")
    end
    post.reload
    blob = post.media.first.blob
    @facebook.fail_on(:upload, /rupload/, "Request processing failed (ProcessingFailedError).", code: "ProcessingFailedError", times: 1)

    copies = 0
    target = nil
    original = InstagramVideo.method(:prepare!)
    InstagramVideo.define_singleton_method(:prepare!) { |*args, **options| copies += 1; target = Pathname(args[1]); original.call(*args, **options) }
    begin
      PostSync.new(post, now: NOW).publish!
    ensure
      InstagramVideo.singleton_class.send(:remove_method, :prepare!)
      InstagramVideo.define_singleton_method(:prepare!, original)
    end

    uploads = @facebook.calls.select { |c| c.method == :upload }
    assert_equal 2, uploads.size
    assert_equal 1, copies
    assert uploads.all? { |c| c.params[:size] == c.params[:bytes] && c.params[:size] < blob.byte_size }, "si carica la copia, più leggera"
    assert_equal blob.checksum, post.reload.media.first.blob.checksum
    assert_not target.dirname.exist?, "la copia si cancella con la cartella temporanea"
  end

  # Il deposito temporaneo dei video (VideoDepot, Cloudflare R2), con un bucket finto.
  def with_depot
    depot = FakeVideoDepot.new
    VideoDepot.enabled = true
    VideoDepot.client_builder = -> { depot }
    yield depot
  ensure
    VideoDepot.enabled = nil
    VideoDepot.client_builder = nil
  end

  test "con il deposito il video va nel bucket, Instagram lo scarica dal link, poi il file si cancella" do
    with_depot do |depot|
      post = make("festa.mp4")
      PostSync.new(post, now: NOW).publish!

      container = media_calls.sole
      assert_equal "REELS", container.params[:media_type]
      assert_match %r{\Ahttps://deposito\.example/instagram/[0-9a-f-]{36}\.mp4\?firma=prova\z}, container.params[:video_url]
      assert_nil container.params[:upload_type]
      assert_empty @facebook.calls.select { |c| c.method == :upload }, "niente caricamento diretto"
      assert_equal %i[put delete], depot.calls.map(&:first)
      assert_empty depot.objects, "dopo la pubblicazione il bucket è vuoto"
      assert_equal "reel", publication(post).remote_kind
    end
  end

  test "con il deposito a Instagram va l'originale, senza copia leggera" do
    with_depot do |depot|
      post = make
      Dir.mktmpdir do |dir|
        source = SampleVideos.make(Pathname(dir).join("festa.mp4"), kbps: 8000)
        post.media.attach(io: File.open(source), filename: "festa.mp4", content_type: "video/mp4")
      end
      post.reload
      sent = nil
      depot.define_singleton_method(:put_object) { |key:, body:, **| sent = body.read; objects[key] = FakeVideoDepot::Object.new(key, Time.current, sent, "video/mp4") }
      PostSync.new(post, now: NOW).publish!
      assert_equal post.media.first.blob.download, sent
    end
  end

  test "con il deposito, se Instagram rifiuta il video, il file si cancella lo stesso e l'errore arriva chiaro" do
    with_depot do |depot|
      post = make("festa.mp4")
      @facebook.respond_to_get("ctr_1", { "status_code" => "ERROR", "status" => "Error: formato non supportato" })
      error = assert_raises(PostSync::Error) { PostSync.new(post, now: NOW).publish! }
      assert_match "Instagram non ha accettato il file (Error: formato non supportato)", error.message
      assert_empty depot.objects
    end
  end

  test "con il deposito si puliscono i file rimasti da pubblicazioni interrotte, passato un giorno" do
    with_depot do |depot|
      depot.leftover!("instagram/vecchio.mp4", 2.days)
      depot.leftover!("instagram/recente.mp4", 1.hour)
      depot.leftover!("altro/vecchio.mp4", 2.days)
      PostSync.new(make("festa.mp4"), now: NOW).publish!
      assert_equal %w[altro/vecchio.mp4 instagram/recente.mp4], depot.objects.keys.sort
    end
  end

  test "se il deposito non accetta il video la pubblicazione si ferma con un messaggio chiaro" do
    with_depot do |depot|
      depot.define_singleton_method(:put_object) { |**| raise "Access Denied" }
      error = assert_raises(PostSync::Error) { PostSync.new(make("festa.mp4"), now: NOW).publish! }
      assert_match "«festa.mp4»: il video non è stato caricato nel deposito temporaneo (Access Denied).", error.message
      assert_empty media_calls
    end
  end

  test "se Instagram non elabora il video in tempo si riprova con un contenitore nuovo, fino a 4 volte" do
    post = make("festa.mp4")
    @facebook.fail_on(:upload, /rupload/, "Request processing failed (ProcessingFailedError).", code: "ProcessingFailedError", times: 2)
    PostSync.new(post, now: NOW).publish!
    assert_equal 3, media_calls.size, "due tentativi falliti, il terzo riesce"
    assert_equal 3, @facebook.calls.count { |c| c.method == :upload }
    assert_equal "reel", publication(post).remote_kind

    @facebook.calls.clear
    other = make("festa.mp4")
    @facebook.fail_on(:upload, /rupload/, "Request processing failed (ProcessingFailedError).", code: "ProcessingFailedError")
    error = assert_raises(PostSync::Error) { PostSync.new(other, now: NOW).publish! }
    assert_match "Instagram: Request processing failed (ProcessingFailedError). Provato 4 volte.", error.message
    assert_equal 4, media_calls.size

    @facebook.calls.clear
    third = make("festa.mp4")
    @facebook.instance_variable_get(:@failures).clear
    @facebook.fail_on(:upload, /rupload/, "token scaduto", code: 190)
    assert_raises(PostSync::Error) { PostSync.new(third, now: NOW).publish! }
    assert_equal 1, media_calls.size, "gli altri errori non si riprovano"
  end

  test "una storia: una parte per file, senza testo; se una parte non riesce si tolgono quelle già uscite" do
    post = make("1.jpg", "2.jpg", kind: "story")
    PostSync.new(post, now: NOW).publish!
    assert_equal %w[STORIES STORIES], media_calls.map { |c| c.params[:media_type] }
    assert media_calls.none? { |c| c.params.key?(:caption) }
    pub = publication(post)
    assert_equal "story", pub.remote_kind
    assert_equal 2, pub.remote_media_ids.size

    @facebook.calls.clear
    other = make("1.jpg", "2.jpg", kind: "story")
    @facebook.fail_on(:post, %r{/media_publish\z}, "formato non valido", after: 1)
    error = assert_raises(PostSync::Error) { PostSync.new(other, now: NOW).publish! }
    assert_match "Instagram: formato non valido", error.message
    first_part = @facebook.calls.find { |c| c.path == "1784/media_publish" }
    assert first_part
    assert_equal 1, @facebook.paths(:delete).grep(/\Aigm_/).size, "la parte già uscita si toglie"
    assert other.reload.draft?
  end

  test "un'immagine fuori proporzione si adatta con le fasce sfocate, senza tagliare" do
    Dir.mktmpdir do |dir|
      tall = File.join(dir, "alta.png")
      system("convert", "-size", "900x1600", "xc:red", tall, exception: true)
      out = File.join(dir, "out.jpg")
      assert_equal [ 1280, 1600 ], InstagramImage.prepare!(tall, out), "verticale 9:16 portata a 4:5 con fasce ai lati"
      assert_equal "JPEG 1280 1600", `identify -format "%m %w %h" #{out}`.strip

      assert_equal [ 1080, 1920 ], InstagramImage.prepare!(tall, out, story: true), "per una storia 1080×1920"
      wide = File.join(dir, "larga.png")
      system("convert", "-size", "3000x1000", "xc:blue", wide, exception: true)
      assert_equal [ 1440, 754 ], InstagramImage.prepare!(wide, out), "3:1 portata a 1,91:1, larga al massimo 1440"
    end
  end

  test "con il token della pagina i video su Instagram non passano: il post si ferma subito, con un messaggio chiaro" do
    SocialPublishers::Instagram.videos_enabled = nil
    error = assert_raises(PostSync::Error) { PostSync.new(make("festa.mp4"), now: NOW).publish! }
    assert_match "serve il token dell'utente di sistema", error.message
    assert_empty @facebook.calls
  end

  test "con il token dell'utente di sistema i video passano; le foto da ospitare vanno sulla pagina con il suo token" do
    SocialPublishers::Instagram.videos_enabled = nil
    @instagram.update!(access_token: "token-utente-di-sistema")
    used = []
    SocialPublishers::Instagram.client_builder = ->(page) { used << page.access_token; @facebook }

    PostSync.new(make("festa.mp4"), now: NOW).publish!
    assert_equal [ "token-utente-di-sistema" ], used.uniq, "il video va diretto a Instagram"
    assert @facebook.calls.any? { |c| c.method == :post && c.path == "1784/media" && c.params[:media_type] == "REELS" }

    used.clear
    PostSync.new(make("festa.jpg"), now: NOW).publish!
    assert_equal [ "token-utente-di-sistema", "token-di-prova" ], used, "per la foto non pubblicata sulla pagina, il token della pagina"
  ensure
    SocialPublishers::Instagram.client_builder = ->(_page) { @facebook }
  end

  test "una storia che non ha ancora 5 spettatori non ha statistiche: niente errori nel log" do
    post = make("1.jpg", kind: "story", status: :published, publish_at: NOW - 1.hour)
    pub = post.publications.first
    pub.update!(remote_id: "igm_1", remote_kind: "story", remote_media_ids: %w[igm_1])
    @facebook.respond_to_batch(%r{\Aigm_1/}, FacebookGraph::Error.new("Facebook: (#10) Not enough viewers", code: 10))
    result = SocialMetrics::Instagram.new(@instagram).read([ pub.reload ], now: NOW)
    assert_empty result.readings
    assert_empty result.errors
  end

  test "un post senza immagini, o con troppi hashtag, non si pubblica su Instagram" do
    error = assert_raises(PostSync::Error) { PostSync.new(make, now: NOW).publish! }
    assert_match "almeno un'immagine o un video", error.message

    tags = (1..31).map { |i| "#tag#{i}" }.join(" ")
    error = assert_raises(PostSync::Error) { PostSync.new(make("a.jpg", body: tags), now: NOW).publish! }
    assert_match "al massimo 30 hashtag", error.message
    assert_empty @facebook.calls
  end

  # Modifiche e rimozione

  test "un post pubblicato non si modifica su Instagram: la modifica resta nell'app, con un avviso" do
    post = make("a.jpg", status: :published)
    post.publications.first.update!(remote_id: "igm_1", remote_kind: "feed", synced_media_order: post.ordered_media.map(&:blob_id))
    @facebook.respond_to_get("igm_1", { "caption" => "Ciao a tutti" })

    assert_empty PostSync.new(post.reload, now: NOW).update!, "testo e file uguali: niente da dire"

    post.update!(body: "Testo nuovo")
    warnings = PostSync.new(post, now: NOW).update!
    assert_match "non si può modificare", warnings.sole
    assert_empty @facebook.paths(:post), "niente viene cancellato o ripubblicato"
  end

  test "spubblicare cancella il post da Instagram" do
    post = make("a.jpg", status: :published)
    post.publications.first.update!(remote_id: "igm_1", remote_kind: "feed")
    PostSync.new(post.reload, now: NOW).unpublish!
    assert_equal [ "igm_1" ], @facebook.paths(:delete)
    assert post.reload.draft?
    assert_nil publication(post).remote_id
  end

  # Programmazione

  test "un post su Facebook e Instagram: Facebook lo programma da sé, Instagram aspetta l'app" do
    post = make("a.jpg", pages: [ social_pages(:facebook), @instagram ], publish_at: NOW + 2.hours)
    PostSync.new(post, now: NOW).schedule!

    assert post.reload.scheduled?
    assert_equal 1, @facebook.calls.count { |c| c.path == "1234/feed" }
    assert_empty media_calls
    assert_nil publication(post).remote_id

    # All'ora stabilita, con l'app accesa: esce su Instagram e il post diventa pubblicato.
    SocialScheduler.tick!(now: NOW + 2.hours + 30.seconds)
    assert_equal 1, media_calls.size
    assert publication(post).on_social?
    assert post.reload.published?
  end

  test "all'ora stabilita l'app era spenta: niente pubblicazione in ritardo, il post resta segnato" do
    post = make("a.jpg", publish_at: NOW + 1.hour)
    PostSync.new(post, now: NOW).schedule!

    SocialScheduler.tick!(now: NOW + 3.hours)
    assert_empty media_calls
    assert post.reload.draft?, "uscito da nessuna parte: torna bozza, con la sua data"
    pub = publication(post)
    assert pub.missed?
    assert_match "in quel momento l'app era spenta", pub.sync_error
    assert_equal [ pub ], post.missed_publications

    # Ripubblicarlo è una scelta della persona: Pubblica Ora toglie il segno.
    PostSync.new(post, now: NOW + 3.hours).publish!
    assert_not publication(post).missed?
  end

  test "uscito su Facebook ma non su Instagram: pubblicato, con Instagram da pubblicare su richiesta" do
    post = make("a.jpg", pages: [ social_pages(:facebook), @instagram ], publish_at: NOW + 1.hour)
    PostSync.new(post, now: NOW).schedule!
    SocialScheduler.tick!(now: NOW + 2.hours)

    assert post.reload.published?
    assert publication(post).missed?
    assert_empty media_calls

    PostSync.new(post, now: NOW + 2.hours).publish_missed!
    assert publication(post).on_social?
    assert_empty post.reload.missed_publications
  end

  test "un errore all'ora stabilita si riprova al giro dopo; finito il margine resta segnato con l'errore" do
    post = make("a.jpg", publish_at: NOW + 1.minute)
    PostSync.new(post, now: NOW).schedule!
    @facebook.fail_on(:post, %r{/media_publish\z}, "limite raggiunto")
    SocialScheduler.tick!(now: NOW + 2.minutes)
    assert_match "limite raggiunto", publication(post).sync_error
    assert_not publication(post).missed?
    assert post.reload.scheduled?

    SocialScheduler.tick!(now: NOW + 10.minutes)
    assert publication(post).missed?
    assert_match "limite raggiunto", publication(post).sync_error
  end

  test "annullare la programmazione di un post che aspetta l'app non chiama Instagram" do
    post = make("a.jpg")
    PostSync.new(post, now: NOW).schedule!
    PostSync.new(post.reload, now: NOW).unpublish!
    assert post.reload.draft?
    assert_empty @facebook.calls
  end

  # Statistiche

  test "le statistiche di un post: visualizzazioni, persone raggiunte, mi piace fra le reazioni, condivisioni" do
    post = make("a.jpg", status: :published, publish_at: NOW - 1.day)
    pub = post.publications.first
    pub.update!(remote_id: "igm_1", remote_kind: "feed")
    @facebook.respond_to_batch(%r{\Aigm_1/insights}, { "data" => [
      { "name" => "views", "values" => [ { "value" => 120 } ] }, { "name" => "reach", "values" => [ { "value" => 80 } ] },
      { "name" => "likes", "values" => [ { "value" => 9 } ] } ] })

    assert_equal 1, PostMetrics.refresh([ pub.reload ], now: NOW)
    metric = pub.latest_metric
    assert_equal [ 120, 80, 9, 0 ], [ metric.total_views, metric.total_reach, metric.total_reactions, metric.total_shares ]
  end

  test "le statistiche di una storia si sommano sulle parti; scaduta non si chiedono più" do
    post = make("1.jpg", "2.jpg", kind: "story", status: :published, publish_at: NOW - 2.hours)
    pub = post.publications.first
    pub.update!(remote_id: "igm_1", remote_kind: "story", remote_media_ids: %w[igm_1 igm_2])
    @facebook.respond_to_batch(%r{\Aigm_1/}, { "data" => [ { "name" => "views", "values" => [ { "value" => 10 } ] }, { "name" => "reach", "values" => [ { "value" => 7 } ] } ] })
    @facebook.respond_to_batch(%r{\Aigm_2/}, { "data" => [ { "name" => "views", "values" => [ { "value" => 6 } ] }, { "name" => "reach", "values" => [ { "value" => 5 } ] } ] })

    PostMetrics.refresh([ pub.reload ], now: NOW)
    assert_equal [ 16, 7 ], [ pub.latest_metric.total_views, pub.latest_metric.total_reach ]

    @facebook.batches.clear
    PostMetrics.refresh([ pub.reload ], now: NOW + 1.day)
    assert_empty @facebook.batches.flatten
  end

  test "le statistiche dell'account giorno per giorno, con i follower di adesso sul giorno più recente" do
    @facebook.respond_to_batch(/metric=views/, { "data" => [ { "name" => "views", "total_value" => { "value" => 40 } },
                                                             { "name" => "reach", "total_value" => { "value" => 25 } },
                                                             { "name" => "total_interactions", "total_value" => { "value" => 3 } } ] })
    @facebook.respond_to_batch(/\Ametric=reach|insights\?metric=reach&/, { "data" => [ { "name" => "reach", "total_value" => { "value" => 60 } } ] })
    @facebook.respond_to_get("1784", { "followers_count" => 12 })

    result = SocialMetrics::Instagram.new(@instagram).read_page(from: Date.new(2026, 10, 29), to: Date.new(2026, 10, 31))
    assert_equal 3, result.readings.size
    day = result.readings[Date.new(2026, 10, 31)]
    assert_equal({ views: 40, reach: 25, engagements: 3, reach_week: 60, followers: 12 }, day)
    assert_nil result.readings[Date.new(2026, 10, 30)][:followers]
  end

  # Importazione

  test "i post pubblicati direttamente su Instagram arrivano nell'app; le storie no" do
    organizations(:creola).update!(social_sync_since: Date.new(2026, 10, 1))
    @facebook.respond_to_get("1784/media", { "data" => [
      { "id" => "ig_10", "caption" => "Una giornata al parco", "media_type" => "IMAGE", "media_product_type" => "FEED",
        "media_url" => "https://scontent.cdninstagram.com/parco.jpg", "permalink" => "https://www.instagram.com/p/ABC/",
        "timestamp" => "2026-10-20T08:00:00+0000" },
      { "id" => "ig_11", "media_type" => "IMAGE", "media_product_type" => "STORY", "timestamp" => "2026-10-21T08:00:00+0000" }
    ] })
    FacebookMedia.fetcher = ->(_uri, path, _max) { FileUtils.cp(file_fixture("sample.jpg"), path) }

    summary = SocialImport::PageSync.new(@instagram, organizations(:creola), now: NOW).sync!
    assert_equal 1, summary.created
    post = organizations(:creola).posts.find_by!(origin: "instagram")
    assert_equal "Una giornata al parco", post.title
    assert post.published?
    assert_equal 1, post.media.count
    assert_equal "https://www.instagram.com/p/ABC/", post.publications.first.remote_url
  ensure
    FacebookMedia.fetcher = nil
  end

  test "il testo di un post dell'app non torna indietro da Instagram, dove non si può modificare" do
    post = make("a.jpg", body: "Testo corretto nell'app", status: :published, publish_at: Time.zone.parse("2026-10-20 10:00"))
    post.publications.first.update!(remote_id: "ig_10", remote_kind: "feed")
    organizations(:creola).update!(social_sync_since: Date.new(2026, 10, 1))
    @facebook.respond_to_get("1784/media", { "data" => [
      { "id" => "ig_10", "caption" => "Testo vecchio", "media_type" => "IMAGE", "media_product_type" => "FEED",
        "media_url" => "https://scontent.cdninstagram.com/a.jpg", "timestamp" => "2026-10-20T08:00:00+0000" } ] })

    SocialImport::PageSync.new(@instagram, organizations(:creola), now: NOW).sync!
    assert_equal "Testo corretto nell'app", post.reload.body
  end
end
