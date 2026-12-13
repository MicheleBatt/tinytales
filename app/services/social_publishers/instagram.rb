module SocialPublishers
  # Pubblica e toglie i post e le storie di un account Instagram professionale, con le Graph API (Instagram con
  # accesso tramite Facebook: permessi instagram_basic, instagram_content_publish, instagram_manage_contents).
  #
  # Come funziona Instagram (documentazione di Meta e prova reale del 10/12/2026 sulla Schola):
  # - si crea un «contenitore» per ogni file (/{ig}/media), si aspetta che Instagram lo abbia preparato (status_code
  #   FINISHED) e lo si pubblica (/{ig}/media_publish);
  # - le immagini Instagram le vuole da un indirizzo pubblico: l'app le carica come foto non pubblicate della pagina
  #   Facebook collegata (invisibili sulla pagina), passa a Instagram il loro indirizzo e dopo la pubblicazione le
  #   cancella. Solo JPEG, e nel feed solo proporzioni fra 4:5 e 1,91:1: le prepara InstagramImage;
  # - i video: un video da solo esce come reel. A Instagram va l'originale o, se serve, una copia (InstagramVideo).
  #   Caricato direttamente (upload_type=resumable, su rupload.facebook.com), Instagram lo elabora mentre lo riceve e,
  #   se ci mette più di ~30 secondi, risponde ProcessingFailedError: capita più spesso con i video lunghi e quando i
  #   server di Meta sono carichi (prove reali del 12/12/2026). Dal 13/12/2026 c'è il deposito temporaneo su Cloudflare R2
  #   (VideoDepot): Instagram scarica il video da un link firmato (video_url) e lo elabora con calma, senza limite di
  #   durata. Il caricamento diretto resta solo se il deposito manca: allora l'app riprova da capo, con un contenitore
  #   nuovo, fino a VIDEO_UPLOAD_ATTEMPTS volte, e Claude fa i video per Instagram di MAX_VIDEO_SECONDS al massimo.
  #   Dagli indirizzi dei server di Facebook Instagram non scarica (video_url e file_url: «Blocked by fwdproxy»,
  #   10 e 12/12/2026), da R2 sì.
  #   ATTENZIONE (prove reali del 10/12/2026): con il token della pagina il caricamento diretto risponde 500
  #   (ProcessingFailedError), e un indirizzo dei server di Facebook Instagram non lo scarica («Blocked by fwdproxy»,
  #   errore 2207076). Funziona con il token di un «utente di sistema» del portfolio business che possiede la pagina
  #   (bin/rails social:instagram:token): i video si pubblicano solo se l'account Instagram ha un token suo, diverso
  #   da quello della pagina Facebook (videos?). Le foto da ospitare restano sulla pagina, con il token della pagina;
  # - più file insieme fanno un carosello (fino a 20, foto e video anche mescolati), con un testo solo;
  # - una storia è fatta di parti, una per file, pubblicate una dopo l'altra; senza testo, i video al massimo 60 secondi;
  # - Instagram non programma niente: all'ora stabilita pubblica l'app (SocialScheduler), se è accesa;
  # - di un post pubblicato non si cambia niente, né testo né file: le API permettono solo di cancellarlo.
  #   Le modifiche restano nell'app, con un avviso (scelta di Michele del 10/12/2026).
  class Instagram
    CAPTION_MAX = 2200
    HASHTAGS_MAX = 30
    CAROUSEL_MAX = 20
    # Quanto aspettare che Instagram prepari un contenitore: le foto in pochi secondi, i video anche qualche minuto.
    IMAGE_WAIT = 60
    VIDEO_WAIT = 300
    POLL_EVERY = 3

    # Oltre i 40 secondi il caricamento diretto fallisce spesso (vedi sopra): Claude lo sa (istruzioni.md).
    # Con il deposito temporaneo (VideoDepot) Instagram scarica il video da sé e il limite non c'è: video_seconds_limit.
    MAX_VIDEO_SECONDS = 40
    # Quanto aspettare che Instagram scarichi ed elabori un video dal deposito (3 minuti di video: meno di 2 minuti).
    LINKED_VIDEO_WAIT = 900
    # Quante volte provare a caricare un video, e quanto aspettare fra un tentativo e l'altro.
    VIDEO_UPLOAD_ATTEMPTS = 4
    VIDEO_RETRY_PAUSE = 10

    # Nei test si sostituiscono con un client finto e con un'attesa che non aspetta.
    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }
    cattr_accessor :pause, default: ->(seconds) { sleep(seconds) }
    # I video su Instagram: nil = solo con il token dell'utente di sistema (videos?); nei test true o false.
    cattr_accessor :videos_enabled, default: nil

    # Instagram non programma: all'ora stabilita pubblica l'app.
    def self.native_schedule?(_post) = false

    # Il limite di durata dei video per Instagram, o nil se non c'è (con il deposito temporaneo).
    def self.video_seconds_limit = VideoDepot.configured? ? nil : MAX_VIDEO_SECONDS

    def initialize(page, client: nil)
      unless page.connected?
        raise PublishError, "L'account Instagram «#{page.name}» non è ancora collegato: esegui " \
                            "«bin/rails social:facebook:connect» per la pagina Facebook a cui è collegato."
      end

      @page = page
      @client = client || self.class.client_builder.call(page)
    end

    def publish(post, now: Time.current)
      check!(post)
      Dir.mktmpdir("instagram-", Rails.root.join("tmp")) do |dir|
        @dir = Pathname(dir)
        @hosted = []
        post.story? ? create_story(post) : create_post(post)
      ensure
        Array(@hosted).each { |id| delete_quietly(id, client: @facebook_client) }
      end
    end

    # I video passano solo con un token dell'account Instagram diverso da quello della pagina Facebook: quello
    # dell'utente di sistema (vedi sopra). Con il token della pagina Meta li rifiuta.
    def videos?
      return videos_enabled unless videos_enabled.nil?

      facebook = @page.organization.social_page(:facebook)
      @page.access_token.present? && @page.access_token != facebook&.access_token
    end

    def schedule(_post, now: Time.current)
      raise PublishError, "Instagram non programma i post: all'ora stabilita li pubblica l'app."
    end

    # Controlla, senza chiamare Instagram, che il post o la storia si possano pubblicare.
    def check!(post)
      media = post.ordered_media
      noun = post.story? ? "una storia" : "un post"
      raise PublishError, "Su Instagram #{noun} deve avere almeno un'immagine o un video." if media.empty?
      if !videos? && (video = media.find(&:video?))
        raise PublishError, "«#{video.filename}» è un video: per pubblicare video su Instagram serve il token dell'utente " \
                            "di sistema («bin/rails social:instagram:token»). Togli Instagram da questo post, oppure il video."
      end

      if post.story?
        too_long = media.find { |file| file.video? && file.blob.metadata["duration"].to_f > Post::STORY_VIDEO_MAX + 0.5 }
        if too_long
          raise PublishError, "«#{too_long.filename}» dura #{too_long.blob.metadata["duration"].to_f.round} secondi: " \
                              "su Instagram il video di una storia dura al massimo #{Post::STORY_VIDEO_MAX} secondi."
        end
      else
        if media.size > CAROUSEL_MAX
          raise PublishError, "Su Instagram un post ha al massimo #{CAROUSEL_MAX} fra foto e video: questo ne ha #{media.size}."
        end
        if post.body.to_s.length > CAPTION_MAX
          raise PublishError, "Su Instagram il testo di un post ha al massimo #{CAPTION_MAX} caratteri: questo ne ha #{post.body.length}."
        end
        hashtags = post.body.to_s.scan(/#[[:word:]]+/).size
        raise PublishError, "Su Instagram un post ha al massimo #{HASHTAGS_MAX} hashtag: questo ne ha #{hashtags}." if hashtags > HASHTAGS_MAX
      end
    end

    # Su Instagram non si modifica niente di quello che è già pubblicato: le modifiche valgono solo nell'app.
    def update(publication, post, now: Time.current)
      warnings = []
      media_changed = publication.synced_media_order != post.ordered_media.map(&:blob_id)
      if post.story?
        if media_changed
          warnings << "Una storia già pubblicata su Instagram non si può modificare: le immagini e i video cambiati valgono " \
                      "solo nell'app. Per pubblicarli, spubblica la storia e pubblicala di nuovo."
        end
      elsif media_changed || caption_changed?(publication, post)
        warnings << "Su Instagram un post già pubblicato non si può modificare: le modifiche a testo, foto e video valgono " \
                    "solo nell'app. Per portarle su Instagram spubblica il post e pubblicalo di nuovo " \
                    "(mi piace e commenti raccolti fin qui andranno persi)."
      end
      Result.new(remote_id: publication.remote_id, remote_kind: publication.remote_kind,
                 remote_media_ids: publication.remote_media_ids, warnings:)
    end

    # Toglie il post (o tutte le parti della storia) da Instagram. Se non c'è più, va bene lo stesso;
    # una storia scaduta sul social non si vede più: non c'è niente da togliere.
    def remove(publication, now: Time.current)
      if publication.story?
        return if publication.post&.story_expired?(now)

        publication.remote_media_ids.each { |id| delete_quietly(id, ignore_errors: false) }
      else
        delete_quietly(publication.remote_id, ignore_errors: false)
      end
    end

    private

    def create_post(post)
      media = post.ordered_media
      if media.one?
        file = media.first
        container = file.video? ? video_container(file, media_type: "REELS", caption: post.body) :
                                  image_container(file, caption: post.body)
        kind = file.video? ? "reel" : "feed"
      else
        # Instagram taglia tutto il carosello sulla proporzione della prima immagine: le altre si adattano a quella.
        first_image = media.find(&:image?)
        ratio = first_image && first_image.blob.open { |f| InstagramImage.feed_ratio(*InstagramImage.dimensions(f.path)) }
        children = media.map do |file|
          file.video? ? video_container(file, media_type: "VIDEO", is_carousel_item: true) :
                        image_container(file, ratio:, is_carousel_item: true)
        end
        container = call { @client.post("#{@page.external_id}/media", { media_type: "CAROUSEL", children: children.join(","), caption: post.body }) }.fetch("id")
        wait_for(container, IMAGE_WAIT)
        kind = "carousel"
      end

      media_id = publish_container(container)
      Result.new(remote_id: media_id, remote_kind: kind, permalink: permalink(media_id))
    end

    # Ogni file una parte della storia. Se una parte non riesce, quelle già uscite si tolgono:
    # meglio nessuna storia che una storia a metà.
    def create_story(post)
      parts = []
      begin
        post.ordered_media.each do |file|
          container = file.video? ? video_container(file, media_type: "STORIES") : image_container(file, story: true, media_type: "STORIES")
          parts << publish_container(container)
        end
      rescue PublishError
        parts.each { |id| delete_quietly(id) }
        raise
      end
      Result.new(remote_id: parts.first, remote_kind: "story", remote_media_ids: parts)
    end

    # Il contenitore di un'immagine: preparata in JPEG, caricata come foto non pubblicata della pagina Facebook,
    # passata a Instagram con il suo indirizzo. Restituisce l'id del contenitore, già pronto.
    def image_container(file, ratio: nil, story: false, **params)
      target = @dir.join("#{file.blob_id}.jpg")
      file.blob.open do |source|
        InstagramImage.prepare!(source.path, target, ratio:, story:)
      rescue InstagramImage::Error => error
        raise PublishError, "«#{file.filename}»: #{error.message}."
      end

      url = host(target, file.filename.base)
      container = call { @client.post("#{@page.external_id}/media", { image_url: url, **params.compact }) }.fetch("id")
      wait_for(container, IMAGE_WAIT)
      container
    end

    # Il contenitore di un video. Con il deposito temporaneo (VideoDepot) Instagram lo scarica da un link: va
    # l'originale, o una copia se è fuori dalle specifiche dei reel. Senza deposito lo si carica direttamente, in una
    # copia leggera, e se Instagram non riesce a elaborarlo in tempo (ProcessingFailedError) si riprova da capo con un
    # contenitore nuovo (quello fallito scade da solo). La copia (InstagramVideo) si fa una volta sola nella cartella
    # temporanea della pubblicazione e si cancella con lei; se non riesce, va l'originale.
    def video_container(file, media_type:, **params)
      if VideoDepot.configured?
        return linked_video_container(file, video_copy(file, mode: :download), media_type:, **params)
      end

      light = video_copy(file, mode: :light)
      attempt = 0
      begin
        attempt += 1
        start = call { @client.post("#{@page.external_id}/media", { media_type:, upload_type: "resumable", **params.compact }) }
        container = start.fetch("id")
        url = start["uri"].presence || "https://rupload.facebook.com/ig-api-upload/#{FacebookGraph::Client::VERSION}/#{container}"
        if light
          File.open(light, "rb") { |io| @client.upload_video(url, io, File.size(light)) }
        else
          file.blob.open { |io| @client.upload_video(url, io, file.blob.byte_size) }
        end
      rescue FacebookGraph::Error => error
        if error.code == "ProcessingFailedError" && attempt < VIDEO_UPLOAD_ATTEMPTS
          Rails.logger.info("[instagram] #{file.filename}: Instagram non ha elaborato il video in tempo, tentativo #{attempt + 1}")
          pause.call(VIDEO_RETRY_PAUSE)
          retry
        end
        tries = attempt > 1 ? " Provato #{attempt} volte." : ""
        raise PublishError, "#{error.message.sub(/\AFacebook:/, 'Instagram:')}#{tries}"
      end
      wait_for(container, VIDEO_WAIT)
      container
    end

    # Il video nel deposito temporaneo, il link a Instagram, l'attesa che lo elabori; poi il file si cancella dal deposito.
    def linked_video_container(file, light, media_type:, **params)
      video_path(file, light) do |path|
        VideoDepot.with_link(path, filename: file.filename.to_s, content_type: "video/mp4") do |url|
          container = call { @client.post("#{@page.external_id}/media", { media_type:, video_url: url, **params.compact }) }.fetch("id")
          wait_for(container, LINKED_VIDEO_WAIT)
          container
        end
      end
    rescue VideoDepot::Error => error
      raise PublishError, "«#{file.filename}»: #{error.message}."
    end

    def video_path(file, light)
      return yield(light.to_s) if light

      file.blob.open { |io| yield io.path }
    end

    def video_copy(file, mode:)
      file.blob.open { |source| InstagramVideo.prepare!(source.path, @dir.join("#{file.blob_id}.mp4"), mode:) }
    rescue InstagramVideo::Error => error
      Rails.logger.warn("[instagram] #{file.filename}: copia per Instagram non riuscita (#{error.message}), va l'originale")
      nil
    end

    # La foto non pubblicata sulla pagina Facebook collegata, e il suo indirizzo alla risoluzione più alta.
    def host(path, name)
      facebook = @page.organization.social_page(:facebook)
      unless facebook&.external_id.present?
        raise PublishError, "Per pubblicare immagini su Instagram serve la pagina Facebook a cui l'account è collegato."
      end

      # Sulla pagina si pubblica con il token della pagina, anche quando Instagram ha quello dell'utente di sistema.
      @facebook_client ||= facebook.access_token == @page.access_token ? @client : self.class.client_builder.call(facebook)
      photo = File.open(path) do |io|
        call { @facebook_client.post("#{facebook.external_id}/photos", { published: false }, files: { "source" => { io:, filename: "#{name}.jpg", content_type: "image/jpeg" } }) }
      end
      id = photo.fetch("id")
      @hosted << id
      images = Array(call { @facebook_client.get(id, fields: "images") }["images"])
      images.max_by { |image| image["width"].to_i }&.dig("source").presence or
        raise PublishError, "Facebook non ha dato l'indirizzo dell'immagine da passare a Instagram."
    end

    # Aspetta che Instagram abbia preparato il contenitore (foto scaricata, video elaborato).
    def wait_for(container, seconds)
      waited = 0
      loop do
        status = call { @client.get(container, fields: "status_code,status") }
        case status["status_code"]
        when "FINISHED", "PUBLISHED" then return
        when "ERROR", "EXPIRED"
          raise PublishError, "Instagram non ha accettato il file (#{status['status'].presence || status['status_code']})."
        end
        raise PublishError, "Instagram ci sta mettendo troppo a preparare il file: riprova fra qualche minuto." if waited >= seconds

        pause.call(POLL_EVERY)
        waited += POLL_EVERY
      end
    end

    def publish_container(container)
      call { @client.post("#{@page.external_id}/media_publish", { creation_id: container }) }.fetch("id")
    end

    def permalink(media_id)
      call { @client.get(media_id, fields: "permalink") }["permalink"]
    rescue PublishError
      nil # il post è uscito: senza indirizzo si apre il profilo
    end

    def caption_changed?(publication, post)
      caption = call { @client.get(publication.remote_id, fields: "caption") }["caption"]
      same_text(caption) != same_text(post.body)
    rescue PublishError
      false
    end

    def same_text(text) = text.to_s.gsub("\r\n", "\n").strip

    def delete_quietly(id, ignore_errors: true, client: @client)
      call { (client || @client).delete(id) }
    rescue PublishError => error
      raise unless ignore_errors || error.cause.is_a?(FacebookGraph::Error) && missing_object?(error.cause)
    end

    # Codice 100 con sottocodice 33: l'oggetto non esiste più (già cancellato, a mano o dal social).
    def missing_object?(error) = error.code.to_i == 100 && error.subcode.to_i == 33

    # Gli errori arrivano dalle Graph API di Meta con «Facebook:» davanti: qui parlano di Instagram.
    def call
      yield
    rescue FacebookGraph::Error => error
      raise PublishError, error.message.sub(/\AFacebook:/, "Instagram:")
    end
  end
end
