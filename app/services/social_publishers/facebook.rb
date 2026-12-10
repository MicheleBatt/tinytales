module SocialPublishers
  # Pubblica, programma, modifica e toglie i post di una pagina Facebook con le Graph API.
  #
  # Regole di Facebook di cui tenere conto:
  # - si può programmare fra 10 minuti e 30 giorni da adesso;
  # - un post può avere più foto oppure un solo video;
  # - di un post già pubblicato si può cambiare il testo, non le foto;
  # - un'app può modificare solo i post che ha creato lei.
  #
  # E per le storie (verificato il 9/12/2026 con tre foto sulla pagina di Creola):
  # - ogni immagine o video è una storia a sé: pubblicate una dopo l'altra, sul social si vedono in sequenza;
  # - una foto si carica non pubblicata (/photos) e poi diventa storia (/photo_stories); un video si apre
  #   (/video_stories, start), si carica su rupload.facebook.com e si pubblica (/video_stories, finish), al massimo 60 secondi;
  # - niente testo, e niente programmazione: Facebook pubblica una storia subito (programmata, la pubblica l'app
  #   all'ora stabilita: SocialScheduler);
  # - una storia pubblicata non si modifica; dopo 24 ore scade da sola.
  class Facebook
    MIN_LEAD = 10.minutes
    MAX_LEAD = 30.days

    # Nei test si sostituisce con un client finto.
    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }

    def initialize(page, client: nil)
      unless page.connected?
        raise PublishError, "La pagina «#{page.name}» non è ancora collegata a Facebook: " \
                            "esegui «bin/rails social:facebook:connect» (istruzioni nel README)."
      end

      @page = page
      @client = client || self.class.client_builder.call(page)
    end

    # Facebook programma da sé i post; le storie programmate le pubblica l'app all'ora stabilita.
    def self.native_schedule?(post) = !post.story?

    def publish(post, now: Time.current)
      post.story? ? create_story(post) : create(post, scheduled_at: nil, now:)
    end

    # Controlla, senza chiamare Facebook, che il post o la storia si possano pubblicare.
    def check!(post)
      post.story? ? check_story!(post) : check_post!(post)
    end

    def schedule(post, now: Time.current)
      raise PublishError, "Facebook non programma le storie: all'ora stabilita le pubblica l'app." if post.story?

      check_schedule_window!(post.publish_at, now)
      create(post, scheduled_at: post.publish_at, now:)
    end

    # Un post programmato non ha ancora reazioni: lo ricreiamo con testo, file e ora nuovi.
    # Di un post pubblicato aggiorniamo il testo; le foto Facebook non le lascia cambiare.
    def update(publication, post, now: Time.current)
      return story_unchanged(publication, post) if post.story?

      if post.scheduled?
        # Prima il nuovo, poi via il vecchio: se qualcosa va storto, su Facebook resta almeno una versione.
        check_schedule_window!(post.publish_at, now)
        replacement = create(post, scheduled_at: post.publish_at, now:)
        begin
          remove(publication)
          replacement
        rescue PublishError => error
          replacement.with(warnings: [ "la versione programmata precedente non è stata tolta (#{error.message}): " \
                                       "cancellala a mano da Meta Business Suite, altrimenti uscirà due volte." ])
        end
      else
        field = publication.remote_kind == "video" ? :description : :message
        call { @client.post(publication.remote_id, { field => post.body }) }

        warnings = []
        if publication.synced_media_order != post.ordered_media.map(&:blob_id)
          warnings << "Su Facebook le foto e i video di un post già pubblicato non si possono cambiare: " \
                      "è stato aggiornato solo il testo. Per cambiare i file, spubblica il post e pubblicalo di nuovo."
        end
        Result.new(remote_id: publication.remote_id, remote_kind: publication.remote_kind,
                   remote_media_ids: publication.remote_media_ids, warnings:)
      end
    end

    # Toglie il post dalla pagina. Se su Facebook non c'è più, va bene lo stesso.
    # Di una storia si tolgono tutte le sue parti; se è già scaduta, sul social non c'è più niente da togliere.
    def remove(publication, now: Time.current)
      if publication.story?
        return if publication.post&.story_expired?(now)

        publication.remote_media_ids.each { |id| delete_quietly(id, ignore_errors: false) }
      else
        delete_quietly(publication.remote_id, ignore_errors: false)
        publication.remote_media_ids.each { |id| delete_quietly(id) }
      end
    end

    private

    def check_post!(post)
      media = post.ordered_media
      videos = media.select(&:video?)
      if videos.any? && (videos.size > 1 || media.size > videos.size)
        raise PublishError, "Su Facebook un post può avere più foto oppure un solo video, non entrambi."
      end
      raise PublishError, "Il post non ha né testo né immagini: su Facebook non uscirebbe niente." if post.body.blank? && media.empty?
    end

    def check_story!(post)
      media = post.ordered_media
      raise PublishError, "La storia non ha immagini né video: aggiungine almeno uno." if media.empty?

      too_long = media.find { |file| file.video? && file.blob.metadata["duration"].to_f > Post::STORY_VIDEO_MAX + 0.5 }
      return unless too_long

      raise PublishError, "«#{too_long.filename}» dura #{too_long.blob.metadata["duration"].to_f.round} secondi: " \
                          "su Facebook il video di una storia dura al massimo #{Post::STORY_VIDEO_MAX} secondi."
    end

    def create(post, scheduled_at:, now:)
      check_post!(post)
      media = post.ordered_media
      videos = media.select(&:video?)
      images = media.select(&:image?)

      timing = scheduled_at ? { published: false, scheduled_publish_time: scheduled_at.to_i } : { published: true }

      if videos.one?
        response = upload(videos.first, "#{@page.external_id}/videos", { description: post.body, **timing }, video: true)
        Result.new(remote_id: response.fetch("id"), remote_kind: "video")
      else
        photo_ids = []
        begin
          images.each do |image|
            photo_ids << upload(image, "#{@page.external_id}/photos", { published: false, temporary: scheduled_at.present? }).fetch("id")
          end
          params = { message: post.body, **timing }
          photo_ids.each_with_index { |id, i| params[:"attached_media[#{i}]"] = { media_fbid: id } }
          response = call { @client.post("#{@page.external_id}/feed", params) }
        rescue PublishError
          photo_ids.each { |id| delete_quietly(id) }
          raise
        end
        Result.new(remote_id: response.fetch("id"), remote_kind: "feed", remote_media_ids: photo_ids)
      end
    end

    # Una storia: ogni file, nell'ordine, diventa una storia della pagina. Se una parte non riesce, quelle già
    # uscite si tolgono: meglio nessuna storia che una storia a metà.
    # remote_id è la prima parte, remote_media_ids sono tutte le parti (per toglierle e per le statistiche).
    def create_story(post)
      check_story!(post)
      media = post.ordered_media

      parts = []
      begin
        media.each { |file| parts << (file.video? ? video_story(file) : photo_story(file)) }
      rescue PublishError
        parts.each { |id| delete_quietly(id) }
        raise
      end
      Result.new(remote_id: parts.first, remote_kind: "story", remote_media_ids: parts)
    end

    def photo_story(image)
      photo_id = upload(image, "#{@page.external_id}/photos", { published: false }).fetch("id")
      response = call { @client.post("#{@page.external_id}/photo_stories", { photo_id: }) }
      response.fetch("post_id") { raise PublishError, "Facebook non ha pubblicato la storia con «#{image.filename}»." }
    end

    def video_story(video)
      start = call { @client.post("#{@page.external_id}/video_stories", { upload_phase: "start" }) }
      video_id, url = start.values_at("video_id", "upload_url")
      raise PublishError, "Facebook non ha preparato il caricamento di «#{video.filename}»." if video_id.blank? || url.blank?

      video.blob.open { |file| call { @client.upload_video(url, file, video.blob.byte_size) } }
      response = call { @client.post("#{@page.external_id}/video_stories", { video_id:, upload_phase: "finish" }) }
      response.fetch("post_id") { raise PublishError, "Facebook non ha pubblicato la storia con «#{video.filename}»." }
    end

    # Una storia già pubblicata su Facebook non si modifica: titolo e note restano dell'app, e i file nuovi valgono solo qui.
    def story_unchanged(publication, post)
      warnings = []
      if publication.synced_media_order != post.ordered_media.map(&:blob_id)
        warnings << "Una storia già pubblicata non si può modificare: le immagini e i video cambiati valgono solo nell'app. " \
                    "Per pubblicarli, spubblica la storia e pubblicala di nuovo."
      end
      Result.new(remote_id: publication.remote_id, remote_kind: publication.remote_kind,
                 remote_media_ids: publication.remote_media_ids, warnings:)
    end

    def upload(attachment, path, params, video: false)
      attachment.blob.open do |file|
        source = { io: file, filename: attachment.filename.to_s, content_type: attachment.content_type }
        call { @client.post(path, params, files: { "source" => source }, video:) }
      end
    end

    def check_schedule_window!(time, now)
      if time < now + MIN_LEAD
        raise PublishError, "Facebook programma i post solo da 10 minuti in poi: sposta l'ora più avanti, " \
                            "oppure aspetta l'ora e usa «Pubblica»."
      elsif time > now + MAX_LEAD
        raise PublishError, "Facebook programma i post al massimo 30 giorni prima: " \
                            "tienilo in bozza e programmalo più avanti."
      end
    end

    def delete_quietly(id, ignore_errors: true)
      call { @client.delete(id) }
    rescue PublishError => error
      raise unless ignore_errors || error.cause.is_a?(FacebookGraph::Error) && missing_object?(error.cause)
    end

    # Codice 100 con sottocodice 33: l'oggetto non esiste più (già cancellato da Facebook o a mano).
    def missing_object?(error)
      error.code.to_i == 100 && error.subcode.to_i == 33
    end

    def call
      yield
    rescue FacebookGraph::Error => error
      raise PublishError, error.message
    end
  end
end
