module SocialMetrics
  # Le statistiche dei post di una pagina Facebook (servono i permessi read_insights e pages_read_user_content).
  #
  # Per ogni post, due letture nella stessa richiesta:
  # - dalle statistiche (insights): visualizzazioni (post_media_view), persone raggiunte (post_total_media_view_unique)
  #   e condivisioni (la voce share di post_activity_by_action_type), come totale dalla pubblicazione (period=lifetime);
  # - dal post: le reazioni che ci sono adesso, tipo per tipo, cioè gli stessi numeri che si vedono sotto il post.
  # Le condivisioni NON si leggono dal campo shares del post: conta solo quelle che il token può vedere (le pubbliche),
  # cambia da un'ora all'altra e non coincide con quello che vede ciascuno (dipende da chi guarda). Le statistiche contano
  # tutte le condivisioni fatte, anche private o poi cancellate: più alte di quelle visibili, ma stabili (26/11/2026).
  #   La metrica degli insights post_reactions_by_type_total NON va bene: conta le azioni di reazione, comprese quelle
  #   sulle condivisioni e quelle tolte (per «Benvenuti» il 26/11/2026: 21 contro i 14 visibili).
  # - Tutti i post si leggono con una sola richiesta (batch, 50 letture: 25 post); oltre, più richieste in parallelo.
  # - Un video pubblicato dall'app è spesso un reel: l'id che abbiamo è quello del video, che non ha statistiche.
  #   Si chiede una volta l'id del post che lo contiene (post_id) e lo si ricorda in publications.remote_post_id.
  #
  # Le storie hanno statistiche proprie, una lettura per ogni parte (immagine o video), senza metriche indicate:
  # Facebook dà story_media_view (visualizzazioni), story_total_media_view_unique (persone raggiunte),
  # pages_fb_story_thread_lightweight_reactions (reazioni) e pages_fb_story_shares (condivisioni), dalla pubblicazione
  # (verificato il 9/12/2026). Per la storia intera visualizzazioni, reazioni e condivisioni si sommano; le persone
  # raggiunte no (chi guarda tre parti è una persona sola): vale la parte che ne ha raggiunte di più.
  class Facebook
    STORY_METRICS = { "story_media_view" => :views, "story_total_media_view_unique" => :reach,
                      "pages_fb_story_thread_lightweight_reactions" => :reactions, "pages_fb_story_shares" => :shares }.freeze

    METRICS = { "post_media_view" => :views, "post_total_media_view_unique" => :reach,
                "post_activity_by_action_type" => :activity }.freeze

    # I tipi di reazione del campo reactions, e come si chiamano nel database (in minuscolo).
    REACTION_TYPES = %w[LIKE LOVE CARE HAHA WOW SAD ANGRY].freeze
    REACTIONS_FIELDS = ([ "reactions.limit(0).summary(total_count).as(totale)" ] +
                        REACTION_TYPES.map { |type| "reactions.type(#{type}).limit(0).summary(total_count).as(#{type.downcase})" }).join(",")

    # I campi letti dal post: le reazioni.
    POST_FIELDS = REACTIONS_FIELDS

    # Due letture per post in ogni batch.
    POSTS_PER_BATCH = FacebookGraph::Client::BATCH_LIMIT / 2

    # Gli errori di Meta che vogliono dire «troppe chiamate».
    RATE_LIMIT_CODES = [ 4, 17, 32, 613, 80001 ].freeze

    # Nei test si sostituisce con un client finto.
    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }

    # Le statistiche della pagina (insights della pagina), giorno per giorno, e come si chiamano nel database.
    # Verificate il 2/12/2026: page_follows coincide con followers_count della pagina; per visualizzazioni, interazioni
    # e visite la somma di 7 giorni coincide con il valore settimanale di Facebook. Le metriche vecchie
    # (page_impressions, page_fans) Facebook non le dà più.
    PAGE_METRICS = { "page_follows" => :followers, "page_media_view" => :views, "page_total_media_view_unique" => :reach,
                     "page_post_engagements" => :engagements, "page_views_total" => :page_visits }.freeze
    # Le persone raggiunte in 7 giorni non sono la somma dei giorni: si chiedono a Facebook con period=week.
    PAGE_WEEKLY_METRICS = { "page_total_media_view_unique" => :reach_week }.freeze
    # Facebook dà al massimo 93 giorni per richiesta: finestre di 90 giorni (più un giorno di margine).
    PAGE_WINDOW = 90

    def initialize(page)
      @page = page
    end

    # Le statistiche della pagina nei giorni da from a to compresi: Result con readings { Date => { followers: 50, … } }.
    # Tutte le finestre in una sola batch (due letture per finestra: giornaliera e settimanale).
    # Facebook data ogni valore con la fine del periodo (end_time, mezzanotte della costa pacifica): il giorno è quello prima.
    def read_page(from:, to:)
      @usages = []
      @errors = []
      @rate_limited = false
      windows = (from..to).each_slice(PAGE_WINDOW).map { |days| [ days.first, days.last ] }
      paths = windows.flat_map do |first, last|
        range = "since=#{(first - 1).in_time_zone.to_i}&until=#{(last + 1).in_time_zone.to_i}"
        [ "#{@page.external_id}/insights?metric=#{PAGE_METRICS.keys.join(',')}&period=day&#{range}",
          "#{@page.external_id}/insights?metric=#{PAGE_WEEKLY_METRICS.keys.join(',')}&period=week&#{range}" ]
      end

      days = Hash.new { |hash, day| hash[day] = {} }
      paths.each_slice(FacebookGraph::Client::BATCH_LIMIT) do |slice|
        client = client_builder.call(@page)
        responses = client.batch(slice)
        @usages << client.last_usage
        responses.each do |response|
          next note(nil, response) if response.is_a?(FacebookGraph::Error)

          Array(response["data"]).each do |metric|
            field = (metric["period"] == "week" ? PAGE_WEEKLY_METRICS : PAGE_METRICS)[metric["name"]] or next
            Array(metric["values"]).each do |entry|
              day = Date.parse(entry["end_time"].to_s[0, 10]) - 1 rescue next
              days[day][field] = entry["value"] if (from..to).cover?(day) && entry["value"].is_a?(Integer)
            end
          end
        end
      rescue FacebookGraph::Error => error
        @usages << client&.last_usage
        note(nil, error)
      end

      Result.new(readings: days.to_h, usage: @usages.compact.max_by(&:percent), rate_limited: @rate_limited, errors: @errors)
    end

    def read(publications, now: Time.current) # rubocop:disable Lint/UnusedMethodArgument
      @usages = []
      @errors = []
      @rate_limited = false

      stories, posts = publications.partition(&:story?)
      targets = posts.filter_map { |publication| (id = target_id(publication)) && [ publication, id ] }
      slices = targets.each_slice(POSTS_PER_BATCH).to_a
      readings = read_slices(slices).reduce({}, :merge).merge(read_stories(stories))

      Result.new(readings:, usage: @usages.compact.max_by(&:percent), rate_limited: @rate_limited, errors: @errors)
    end

    private

    # Una sola richiesta si fa qui; più richieste partono insieme, ognuna nel suo thread.
    # In sviluppo i thread che caricano codice devono poterlo fare mentre questo aspetta (guida Rails sui thread).
    def read_slices(slices)
      return slices.map { |slice| read_slice(slice) } if slices.size <= 1

      threads = slices.map { |slice| Thread.new { Rails.application.executor.wrap { read_slice(slice) } } }
      ActiveSupport::Dependencies.interlock.permit_concurrent_loads { threads.map(&:value) }
    end

    def read_slice(slice)
      client = client_builder.call(@page)
      query = "metric=#{METRICS.keys.join(',')}&period=lifetime"
      paths = slice.flat_map { |_, id| [ "#{id}/insights?#{query}", "#{id}?fields=#{POST_FIELDS}" ] }
      responses = client.batch(paths)
      @usages << client.last_usage

      slice.zip(responses.each_slice(2)).each_with_object({}) do |((publication, _), (insights, post)), readings|
        if insights.is_a?(FacebookGraph::Error)
          note(publication, insights)
        elsif (reading = reading_from(insights, post, publication))
          readings[publication.id] = reading
        else
          @errors << "#{label(publication)}: Facebook non ha dato visualizzazioni e persone raggiunte."
        end
      end
    rescue FacebookGraph::Error => error
      @usages << client&.last_usage
      note(nil, error)
      {}
    end

    # Le statistiche delle storie: una lettura per parte, tutte nella stessa batch (più batch se le parti sono tante).
    def read_stories(publications)
      parts = publications.flat_map { |publication| publication.remote_media_ids.map { |id| [ publication, id ] } }
      values = Hash.new { |hash, id| hash[id] = [] }
      parts.each_slice(FacebookGraph::Client::BATCH_LIMIT) do |slice|
        client = client_builder.call(@page)
        responses = client.batch(slice.map { |_, id| "#{id}/insights" })
        @usages << client.last_usage
        slice.zip(responses).each do |(publication, _), response|
          next note(publication, response) if response.is_a?(FacebookGraph::Error)

          reading = Array(response["data"]).to_h { |metric| [ STORY_METRICS[metric["name"]], metric.dig("values", 0, "value") ] }
          values[publication.id] << reading if reading[:views].is_a?(Integer) && reading[:reach].is_a?(Integer)
        end
      rescue FacebookGraph::Error => error
        @usages << client&.last_usage
        note(nil, error)
      end

      publications.each_with_object({}) do |publication, readings|
        list = values[publication.id]
        if list.size < publication.remote_media_ids.size
          @errors << "#{label(publication)}: Facebook non ha dato le statistiche di tutte le parti della storia." if list.size.positive?
          @errors << "#{label(publication)}: Facebook non ha dato le statistiche della storia." if list.empty?
          next
        end

        sum = ->(field) { list.sum { |reading| reading[field].to_i } }
        readings[publication.id] = Reading.new(views: sum.(:views), reach: list.map { |r| r[:reach] }.max,
                                               reactions: sum.(:reactions), reactions_by_type: {}, shares: sum.(:shares))
      end
    end

    def reading_from(insights, post, publication)
      values = Array(insights["data"]).to_h { |metric| [ metric["name"], metric.dig("values", 0, "value") ] }
      views, reach, activity = METRICS.keys.map { |name| values[name] }
      return unless views.is_a?(Integer) && reach.is_a?(Integer)

      # Le azioni sul post per tipo ({"share" => 8, "like" => 6, "comment" => 1}); senza condivisioni manca la voce share.
      shares = activity["share"].to_i if activity.is_a?(Hash)

      if post.is_a?(FacebookGraph::Error)
        note(publication, post) # visualizzazioni e persone si salvano lo stesso
        post = nil
      end
      total, by_type = reactions_from(post)
      Reading.new(views:, reach:, reactions: total, reactions_by_type: by_type, shares:)
    end

    # Le reazioni dal campo del post: il totale e i tipi presenti ({"like" => 12, "love" => 2}).
    # Se Facebook non le dà (errore, permesso mancante), nil.
    def reactions_from(response)
      total = response&.dig("totale", "summary", "total_count")
      return [ nil, {} ] unless total.is_a?(Integer)

      by_type = REACTION_TYPES.map(&:downcase).to_h { |type| [ type, response.dig(type, "summary", "total_count").to_i ] }
      [ total, by_type.select { |_, count| count.positive? } ]
    end


    # L'id da interrogare: quello del post, oppure per un video quello del post che lo contiene.
    def target_id(publication)
      return publication.remote_id unless publication.video?
      return publication.remote_post_id if publication.remote_post_id.present?

      client = client_builder.call(@page)
      post_id = client.get(publication.remote_id, fields: "post_id")["post_id"].to_s
      @usages << client.last_usage
      if post_id.blank?
        @errors << "#{label(publication)}: Facebook non dice in quale post si trova il video."
        return
      end

      post_id = "#{@page.external_id}_#{post_id}" unless post_id.include?("_")
      publication.update_column(:remote_post_id, post_id)
      post_id
    rescue FacebookGraph::Error => error
      note(publication, error)
      nil
    end

    def note(publication, error)
      @rate_limited ||= RATE_LIMIT_CODES.include?(error.code)
      @errors << [ (label(publication) if publication), error.message ].compact.join(": ")
    end

    def label(publication) = "pubblicazione #{publication.id} (#{publication.remote_id})"
  end
end
