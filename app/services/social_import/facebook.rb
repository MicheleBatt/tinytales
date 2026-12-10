module SocialImport
  # I post di una pagina Facebook da un certo giorno in poi, pubblicati e programmati, letti dalle Graph API
  # (servono pages_read_engagement e pages_read_user_content, già concessi). Una lettura per i pubblicati e una per
  # i programmati, con tutti i campi che servono (testo, data, foto, video): di solito due chiamate in tutto.
  class Facebook
    # Un post sul social: ids comprende l'id del post e quelli dei suoi file (un video caricato dall'app ha come id
    # quello del video, non del post: così si riconosce comunque).
    # automatic: un aggiornamento che Facebook pubblica da sé (immagine del profilo o di copertina cambiata…),
    # riconoscibile dalla «storia» che lo accompagna: non è un post da importare.
    # permalink: l'indirizzo del post, quando il social lo dà (Instagram); per Facebook si ricava dall'id.
    Remote = Data.define(:id, :ids, :message, :time, :scheduled, :media, :automatic, :permalink) do
      def initialize(id:, ids:, message:, time:, scheduled:, media:, automatic:, permalink: nil)
        super
      end

      def media_ids = media.map(&:id)
    end
    Media = Data.define(:id, :kind, :url) do
      def video? = kind == "video"
    end
    Result = Data.define(:posts, :complete, :usage, :rate_limited, :errors)

    ATTACHMENTS = "attachments{media_type,type,media,target,subattachments}"
    PUBLISHED_FIELDS = "id,message,story,created_time,#{ATTACHMENTS}"
    SCHEDULED_FIELDS = "id,message,scheduled_publish_time,#{ATTACHMENTS}"
    PAGE_SIZE = 100
    MAX_PAGES = 10 # al massimo 1000 post per lettura: per una pagina di scuola, anni di post

    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }

    def initialize(page)
      @page = page
      @client = client_builder.call(page)
    end

    # complete: true solo se tutte le letture sono andate a buon fine (solo allora si può dire che un post è sparito).
    def read(since:)
      @errors = []
      @rate_limited = false
      published = paged("#{@page.external_id}/posts", fields: PUBLISHED_FIELDS, since: since.to_i, limit: PAGE_SIZE)
                  &.map { |item| remote(item, scheduled: false) }
      scheduled = paged("#{@page.external_id}/scheduled_posts", fields: SCHEDULED_FIELDS, limit: PAGE_SIZE)
                  &.map { |item| remote(item, scheduled: true) }
      Result.new(posts: Array(published) + Array(scheduled), complete: !published.nil? && !scheduled.nil?,
                 usage: @client.last_usage, rate_limited: @rate_limited, errors: @errors)
    end

    # Il file di un video da scaricare (una chiamata): l'indirizzo che Facebook dà con il campo source.
    def video_source(video_id)
      @client.get(video_id, fields: "source")["source"]
    rescue FacebookGraph::Error => error
      @errors << "video #{video_id}: #{error.message}"
      nil
    end

    def client = @client

    # Il testo di un post nato nell'app, se modificato direttamente su Facebook, torna nell'app.
    def syncs_app_text? = true

    private

    # Tutte le pagine dei risultati; nil se una lettura fallisce.
    def paged(path, params)
      items = []
      after = nil
      MAX_PAGES.times do
        response = @client.get(path, params.merge(after ? { after: } : {}))
        items.concat(Array(response["data"]))
        after = response.dig("paging", "cursors", "after")
        break if response.dig("paging", "next").blank? || after.blank?
      end
      items
    rescue FacebookGraph::Error => error
      @rate_limited ||= SocialMetrics::Facebook::RATE_LIMIT_CODES.include?(error.code)
      @errors << "#{path}: #{error.message}"
      nil
    end

    def remote(item, scheduled:)
      media = attachments(item)
      time = scheduled ? Time.zone.at(item["scheduled_publish_time"].to_i) : Time.zone.parse(item["created_time"].to_s)
      Remote.new(id: item["id"].to_s, ids: [ item["id"].to_s, *media.map(&:id) ].compact.uniq,
                 message: item["message"].to_s, time:, scheduled:, media:, automatic: item["story"].present?)
    end

    # Le foto e i video del post, nell'ordine: un allegato solo, o un album (subattachments).
    def attachments(item)
      Array(item.dig("attachments", "data")).flat_map do |attachment|
        children = Array(attachment.dig("subattachments", "data"))
        (children.any? ? children : [ attachment ]).filter_map { |entry| media_of(entry) }
      end
    end

    def media_of(entry)
      id = entry.dig("target", "id").to_s.presence or return
      type = entry["media_type"].to_s.presence || entry["type"].to_s
      if type.include?("video")
        Media.new(id:, kind: "video", url: nil) # l'indirizzo del file si chiede solo se serve scaricarlo
      elsif (url = entry.dig("media", "image", "src")).present?
        Media.new(id:, kind: "photo", url:)
      end
    end
  end
end
