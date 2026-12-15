# Le statistiche di una pagina social in un periodo, pronte per i grafici della scheda dell'organizzazione e per il PDF.
#
# Il periodo è uno di quelli pronti (PERIODS: gli ultimi 30 giorni, 3 mesi…, fino all'ultimo giorno letto) oppure
# va da una data a un'altra scelte con i filtri («Dal», «Al»); se ne manca una vale il periodo pronto.
#
# - I follower: il totale giorno per giorno.
# - Visualizzazioni, persone raggiunte, interazioni e visite: fino a DAILY_UP_TO giorni un punto al giorno; oltre,
#   un giorno solo salta troppo (un post visto molto in un giorno, niente il giorno dopo) e non si legge, quindi ogni
#   punto è la somma dei 7 giorni fino a quel giorno, un punto ogni 7 giorni a ritroso dall'ultimo, così nessuna
#   settimana è a metà. Le persone raggiunte in 7 giorni le conta il social (reach_week): non si sommano i giorni.
# - I post più visti: quelli pubblicati sulla pagina nel periodo, per visualizzazioni all'ultima lettura.
# - Se la pagina ha meno giorni di attività del periodo scelto, conta quanti ne ha (days_count): così una pagina
#   appena aperta ha un punto al giorno anche nel periodo «3 mesi», invece di un solo punto settimanale.
# - Le statistiche partono dal primo giorno con un po' di attività (visualizzazioni, persone, interazioni o visite):
#   per una pagina appena aperta Facebook riempie lo storico chiesto (fino a 2 anni) con follower inventati e tutto il
#   resto a zero, e quei giorni non vanno mostrati.
class PageStats
  # I periodi che si possono scegliere: chiave nell'indirizzo => [nome, giorni].
  PERIODS = { "30" => [ "30 giorni", 30 ], "90" => [ "3 mesi", 90 ], "365" => [ "12 mesi", 365 ],
              "730" => [ "2 anni", PageMetrics::HISTORY_DAYS ] }.freeze
  DEFAULT_PERIOD = "90"
  WEEK = 7
  DAILY_UP_TO = 31
  TOP_POSTS = 5
  ACTIVITY = "COALESCE(views, 0) + COALESCE(reach, 0) + COALESCE(engagements, 0) + COALESCE(page_visits, 0) > 0"

  # I nomi delle misure, per grafici, tabelle e PDF.
  LABELS = { followers: "Follower", views: "Visualizzazioni", reach: "Persone raggiunte", engagements: "Interazioni",
             page_visits: "Visite alla pagina" }.freeze

  def self.period(key) = PERIODS.key?(key.to_s) ? key.to_s : DEFAULT_PERIOD

  # Una data scritta nei filtri (2026-11-30), oppure nil.
  def self.date(value) = (Date.iso8601(value.to_s) if value.present?) rescue nil

  attr_reader :page, :first_day, :last_day, :period, :earliest, :latest

  # period: chiave di PERIODS; from e to: le date scelte con i filtri (Date o nil).
  def initialize(page, period: DEFAULT_PERIOD, from: nil, to: nil)
    @page = page
    @period = self.class.period(period)
    @readings = page.page_metrics.exists?
    @earliest = page.page_metrics.where(Arel.sql(ACTIVITY)).minimum(:measured_on)
    @latest = page.page_metrics.maximum(:measured_on) if @earliest
    from, to = to, from if from && to && from > to
    @to = to
    if @latest
      @last_day = [ to, @latest ].compact.min
      @first_day = [ from || @last_day - PERIODS.fetch(@period).last + 1, @last_day ].min
    end
    # Le date dei filtri uguali a quelle del periodo pronto (il form le mostra già compilate): è quel periodo.
    @custom = (from || to) && !(from == @first_day && [ to, @latest ].compact.min == @last_day && preset_first_day == @first_day)
    @metrics = @latest ? page.page_metrics.where(measured_on: [ @first_day, @earliest ].max..@last_day).order(:measured_on).to_a : []
  end

  # Le statistiche ci sono, ma non nel periodo scelto?
  def data? = !@latest.nil?

  # Il social ha già dato dei numeri, ma la pagina non ha ancora nessuna attività da mostrare?
  def waiting? = @readings && !data?
  def any? = @metrics.any?

  # true se il periodo viene dalle date dei filtri, false se è uno di quelli pronti.
  def custom? = @custom.present?

  # «ultimi 3 mesi» oppure «dal 3 settembre al 1° dicembre 2026».
  def period_label
    range = "dal #{I18n.l(first_day, format: '%-d %B %Y')} al #{I18n.l(last_day, format: '%-d %B %Y')}"
    custom? ? range : "ultimi #{PERIODS.fetch(period).first} (#{range})"
  end

  # I giorni con i dati: dal primo giorno del periodo, o dal primo con attività se la pagina è più giovane del periodo
  # (una pagina con 5 giorni di numeri, nel periodo «3 mesi», ha 5 giorni: un punto al giorno, non un punto solo per la
  # sua unica settimana).
  def days_count = any? ? (last_day - @metrics.first.measured_on).to_i + 1 : 0
  def daily? = days_count <= DAILY_UP_TO

  # [[Date, follower], …]
  def followers = @metrics.filter_map { |metric| [ metric.measured_on, metric.followers ] if metric.followers }

  def followers_now = followers.last&.last

  # Quanti follower in più (o in meno) dal primo giorno del periodo; nil con una lettura sola.
  def followers_change = (followers.last.last - followers.first.last if followers.size >= 2)

  # I punti del grafico di :views, :reach, :engagements o :page_visits: giorno per giorno o per settimane (daily?).
  def series(field) = daily? ? daily(field) : weekly(field)

  # [[Date, valore del giorno], …]
  def daily(field) = @metrics.filter_map { |metric| (value = metric.public_send(field)) && [ metric.measured_on, value ] }

  # [[Date, somma dei 7 giorni fino a quel giorno], …] per :views, :engagements o :page_visits; per :reach le persone
  # raggiunte in quei 7 giorni secondo il social. Le settimane senza nessun valore restano fuori.
  def weekly(field) = week_ends.filter_map { |day| (value = week_value(field, day)) && [ day, value ] }

  # Il totale del periodo per :views, :engagements o :page_visits (nil se il social non l'ha mai dato).
  def total(field)
    values = @metrics.filter_map { |metric| metric.public_send(field) }
    values.sum if values.any?
  end

  # La media al giorno di :views, :engagements o :page_visits nel periodo.
  def daily_average(field) = (total(field).to_f / days_count if total(field) && days_count.positive?)

  # Le interazioni ogni 100 visualizzazioni (nil senza visualizzazioni).
  def engagement_rate
    views = total(:views)
    (total(:engagements).to_f * 100 / views if views.to_i.positive? && total(:engagements))
  end

  # Il giorno con più visualizzazioni: [Date, visualizzazioni], o nil.
  def best_day = daily(:views).max_by(&:last)

  # Le persone raggiunte negli ultimi 7 giorni del periodo.
  def reach_last_week = any? ? week_value(:reach, last_day) : nil

  # I post pubblicati sulla pagina nel periodo.
  def published_posts = posts_in_period.count

  # [[Post, PublicationMetric], …]: i post pubblicati sulla pagina nel periodo, dai più visti, con l'ultima lettura.
  def top_posts(limit = TOP_POSTS)
    return [] unless any?

    latest = PublicationMetric.joins(:publication).where(publications: { id: Publication.where(social_page_id: page.id, post_id: posts_in_period.select(:id)) })
                              .select("DISTINCT ON (publication_metrics.publication_id) publication_metrics.*")
                              .order("publication_metrics.publication_id, publication_metrics.measured_on DESC")
    PublicationMetric.from(latest, :publication_metrics).includes(publication: :post)
                     .order(total_views: :desc).limit(limit).map { |metric| [ metric.publication.post, metric ] }
  end

  # Le righe della tabella dei dati (PDF): giorno per giorno o per settimane, come i grafici, senza quelle tutte vuote.
  # [{ day:, followers:, views:, reach:, engagements:, page_visits: }, …]
  # per_week: true per avere sempre le settimane (il riepilogo per Claude, StatsDigest).
  def rows(per_week: !daily?)
    by_day = @metrics.index_by(&:measured_on)
    days = per_week ? week_ends : @metrics.map(&:measured_on)
    days.map do |day|
      { day:, followers: by_day[day]&.followers,
        **%i[views reach engagements page_visits].index_with { |field| per_week ? week_value(field, day) : by_day[day]&.public_send(field) } }
    end.reject { |row| row.except(:day).values.all?(&:nil?) } # le settimane senza nessun dato non servono
  end

  private

  def preset_first_day = @latest && [ @latest - PERIODS.fetch(@period).last + 1, @last_day ].min

  # Fino all'ultimo giorno letto; se nei filtri c'è «Al», fino a fine di quel giorno.
  def posts_in_period
    upper = @to ? @last_day.end_of_day : nil
    Post.published.where(id: page.publications.select(:post_id), publish_at: first_day.beginning_of_day..upper)
  end

  def week_value(field, day)
    by_day = (@by_day ||= @metrics.index_by(&:measured_on))
    return by_day[day]&.reach_week if field == :reach

    values = (day - WEEK + 1..day).filter_map { |d| by_day[d]&.public_send(field) }
    values.sum if values.any?
  end

  # Un giorno ogni 7, a ritroso dall'ultimo letto, finché la settimana sta tutta nel periodo.
  def week_ends
    return [] unless any?

    days = []
    day = last_day
    while day - WEEK + 1 >= first_day
      days.unshift(day)
      day -= WEEK
    end
    days.presence || [ last_day ]
  end
end
