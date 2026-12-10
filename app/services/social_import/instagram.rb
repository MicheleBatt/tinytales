module SocialImport
  # I post di un account Instagram professionale da un certo giorno in poi, letti dalle Graph API (instagram_basic):
  # foto, video, reel e caroselli del profilo, con testo, data e file. Le storie no: come su Facebook non stanno nel
  # feed e scadono da sole. Instagram non ha post programmati da leggere (non programma niente).
  #
  # Un post nato nell'app e pubblicato anche su Instagram non prende il testo da Instagram (syncs_app_text? false):
  # lì il testo non si può modificare, quindi dopo una modifica nell'app resta diverso, ed è giusto così.
  class Instagram
    FIELDS = "id,caption,media_type,media_product_type,media_url,permalink,timestamp,children{id,media_type,media_url}"
    PAGE_SIZE = 100
    MAX_PAGES = 10

    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }

    def initialize(page)
      @page = page
      @client = client_builder.call(page)
      @video_urls = {}
    end

    def read(since:)
      @errors = []
      @rate_limited = false
      items = paged("#{@page.external_id}/media", fields: FIELDS, since: since.to_i, limit: PAGE_SIZE)
      posts = Array(items).filter_map do |item|
        next if %w[STORY AD].include?(item["media_product_type"])

        time = Time.zone.parse(item["timestamp"].to_s) rescue nil
        next unless time && time >= since

        media = media_of(item)
        Facebook::Remote.new(id: item["id"].to_s, ids: [ item["id"].to_s ], message: item["caption"].to_s, time:,
                             scheduled: false, media:, automatic: false, permalink: item["permalink"])
      end
      Facebook::Result.new(posts:, complete: !items.nil?, usage: @client.last_usage, rate_limited: @rate_limited, errors: @errors)
    end

    # L'indirizzo del file di un video: Instagram lo dà già nella lettura dei post (media_url). Manca per i video con
    # musica protetta da diritti d'autore: allora il video non si scarica.
    def video_source(id) = @video_urls[id]

    def client = @client

    def syncs_app_text? = false

    private

    def media_of(item)
      entries = item["media_type"] == "CAROUSEL_ALBUM" ? Array(item.dig("children", "data")) : [ item ]
      entries.filter_map do |entry|
        id = entry["id"].to_s.presence or next
        if entry["media_type"] == "VIDEO"
          @video_urls[id] = entry["media_url"].presence
          Facebook::Media.new(id:, kind: "video", url: nil)
        elsif (url = entry["media_url"]).present?
          Facebook::Media.new(id:, kind: "photo", url:)
        end
      end
    end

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
      @errors << "#{path}: #{error.message.sub(/\AFacebook:/, 'Instagram:')}"
      nil
    end
  end
end
