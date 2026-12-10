module SocialMetrics
  # Le statistiche di un account Instagram professionale e dei suoi post (permesso instagram_manage_insights).
  #
  # Per ogni post una lettura degli insights, tutte nella stessa batch: visualizzazioni (views), persone raggiunte
  # (reach), mi piace (likes, che nell'app vanno fra le reazioni: Instagram non ha altri tipi) e condivisioni (shares),
  # come totali dalla pubblicazione. Le metriche vecchie (impressions, plays, video_views) Meta non le dà più.
  # Instagram, invece di 0, a volte risponde senza la metrica: vale 0.
  #
  # Le storie: una lettura per parte, come su Facebook; visualizzazioni e condivisioni si sommano, le persone raggiunte
  # no (vale la parte che ne ha raggiunte di più). Instagram dà le statistiche di una storia solo per le 24 ore in cui
  # è visibile: dopo restano quelle salvate (SocialScheduler le rilegge ogni mezz'ora, anche ad app chiusa nel browser).
  #
  # Le statistiche dell'account, giorno per giorno: follower (Instagram dà solo il numero di adesso: si salva sul giorno
  # più recente letto), visualizzazioni, persone raggiunte (del giorno e dei 7 giorni) e interazioni. Le visite al
  # profilo Meta non le dà più (da gennaio 2025). Instagram conserva gli ultimi 90 giorni: se ne leggono al massimo
  # HISTORY_DAYS, due letture per giorno.
  class Instagram
    POST_METRICS = { "views" => :views, "reach" => :reach, "likes" => :reactions, "shares" => :shares }.freeze
    STORY_METRICS = { "views" => :views, "reach" => :reach, "shares" => :shares }.freeze
    PAGE_METRICS = { "views" => :views, "reach" => :reach, "total_interactions" => :engagements }.freeze
    HISTORY_DAYS = 30
    # «Not enough viewers for the media to show insights»: sotto le 5 persone Instagram non dà statistiche (verificato
    # su una storia il 10/12/2026). Non è un errore da segnalare: restano i numeri salvati, o nessuno.
    NOT_ENOUGH_VIEWERS = 10

    cattr_accessor :client_builder, default: ->(page) { FacebookGraph::Client.new(page.access_token) }

    def initialize(page)
      @page = page
    end

    def read(publications, now: Time.current)
      start
      stories, posts = publications.partition(&:story?)
      stories = stories.reject { |publication| publication.post&.story_expired?(now) }
      requests = posts.map { |publication| [ publication, publication.remote_id, POST_METRICS ] } +
                 stories.flat_map { |publication| publication.remote_media_ids.map { |id| [ publication, id, STORY_METRICS ] } }

      values = Hash.new { |hash, id| hash[id] = [] }
      requests.each_slice(FacebookGraph::Client::BATCH_LIMIT) do |slice|
        responses = batch(slice.map { |_, id, metrics| "#{id}/insights?metric=#{metrics.keys.join(',')}" }) or next
        slice.zip(responses).each do |(publication, _, metrics), response|
          next if response.is_a?(FacebookGraph::Error) && response.code.to_i == NOT_ENOUGH_VIEWERS
          next note(publication, response) if response.is_a?(FacebookGraph::Error)

          values[publication.id] << metrics.to_h { |name, field| [ field, value_of(response, name) || 0 ] }
        end
      end

      readings = {}
      posts.each do |publication|
        reading = values[publication.id].first or next
        readings[publication.id] = Reading.new(views: reading[:views], reach: reading[:reach], reactions: reading[:reactions],
                                               reactions_by_type: {}, shares: reading[:shares])
      end
      stories.each do |publication|
        list = values[publication.id]
        next if list.empty? || list.size < publication.remote_media_ids.size

        readings[publication.id] = Reading.new(views: list.sum { |r| r[:views] }, reach: list.map { |r| r[:reach] }.max,
                                               reactions: nil, reactions_by_type: {}, shares: list.sum { |r| r[:shares] })
      end
      finish(readings)
    end

    # Le statistiche dell'account nei giorni da from a to compresi: Result con readings { Date => { views: 12, … } }.
    def read_page(from:, to:)
      start
      from = [ from, to - HISTORY_DAYS + 1 ].max
      days = (from..to).to_a
      paths = days.flat_map do |day|
        [ "#{@page.external_id}/insights?metric=#{PAGE_METRICS.keys.join(',')}&metric_type=total_value&period=day&#{range(day, day)}",
          "#{@page.external_id}/insights?metric=reach&metric_type=total_value&period=day&#{range(day - 6, day)}" ]
      end

      readings = Hash.new { |hash, day| hash[day] = {} }
      paths.each_slice(FacebookGraph::Client::BATCH_LIMIT).with_index do |slice, index|
        responses = batch(slice) or next
        slice_days = days[(index * FacebookGraph::Client::BATCH_LIMIT / 2), slice.size / 2]
        slice_days.zip(responses.each_slice(2)).each do |day, (daily, weekly)|
          if daily.is_a?(FacebookGraph::Error) then note(nil, daily)
          else PAGE_METRICS.each { |name, field| (value = value_of(daily, name)) && readings[day][field] = value }
          end
          if weekly.is_a?(FacebookGraph::Error) then note(nil, weekly)
          elsif (value = value_of(weekly, "reach")) then readings[day][:reach_week] = value
          end
        end
      end

      begin
        client = client_builder.call(@page)
        followers = client.get(@page.external_id, fields: "followers_count")["followers_count"]
        @usages << client.last_usage
        readings[to][:followers] = followers if followers.is_a?(Integer)
      rescue FacebookGraph::Error => error
        note(nil, error)
      end
      finish(readings.to_h)
    end

    private

    def start
      @usages = []
      @errors = []
      @rate_limited = false
    end

    def finish(readings)
      Result.new(readings:, usage: @usages.compact.max_by(&:percent), rate_limited: @rate_limited, errors: @errors)
    end

    def batch(paths)
      client = client_builder.call(@page)
      responses = client.batch(paths)
      @usages << client.last_usage
      responses
    rescue FacebookGraph::Error => error
      @usages << client&.last_usage
      note(nil, error)
      nil
    end

    # Il valore di una metrica: per i post in values (period lifetime), per l'account in total_value.
    def value_of(response, name)
      metric = Array(response["data"]).find { |entry| entry["name"] == name } or return
      value = metric.dig("total_value", "value") || metric.dig("values", 0, "value")
      value if value.is_a?(Integer)
    end

    # Da mezzanotte del primo giorno a mezzanotte del giorno dopo l'ultimo, in ora italiana.
    def range(first, last) = "since=#{first.in_time_zone.to_i}&until=#{(last + 1).in_time_zone.to_i}"

    def note(publication, error)
      @rate_limited ||= Facebook::RATE_LIMIT_CODES.include?(error.code)
      @errors << [ ("pubblicazione #{publication.id} (#{publication.remote_id})" if publication), error.message ].compact.join(": ")
    end
  end
end
