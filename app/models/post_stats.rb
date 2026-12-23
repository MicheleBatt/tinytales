# Le statistiche di un post, sommate su tutte le sue pubblicazioni (Facebook e Instagram).
#
# - Totals: i totali all'ultima lettura (visualizzazioni, persone raggiunte, reazioni con il dettaglio per tipo,
#   condivisioni, e quando sono stati letti). Reazioni e condivisioni sono nil se nessuna lettura le ha
#   (quelle salvate prima del 26/11/2026).
# - Point: i totali in un giorno di lettura, per i grafici dell'andamento. In un giorno in cui un social non è stato
#   letto vale la sua ultima lettura precedente. by_platform ha le stesse misure social per social
#   ({ "facebook" => { views:, reach:, reactions:, shares: }, … }), per le linee dei singoli social nei grafici.
#
# Le persone raggiunte su più social si sommano: chi vede il post su due social conta due volte.
# Nel dettaglio delle reazioni per tipo, i mi piace di Instagram (che ha solo i cuori) contano come cuori.
module PostStats
  Totals = Data.define(:views, :reach, :reactions, :reactions_by_type, :shares, :measured_at)
  Point = Data.define(:day, :views, :reach, :reactions, :reactions_by_type, :shares, :measured_at, :by_platform)

  # Le misure che si mostrano, nell'ordine delle pagine.
  KINDS = %i[views reach reactions shares].freeze

  # Si mostrano solo per i post pubblicati.
  def self.shown?(post) = post.published?

  # { post_id => Totals } per i post indicati che hanno almeno una lettura. Una sola query, qualunque sia lo storico.
  def self.latest(post_ids)
    latest = PublicationMetric.joins(publication: :social_page).where(publications: { post_id: post_ids })
                              .select("DISTINCT ON (publication_metrics.publication_id) publication_metrics.*, " \
                                      "publications.post_id AS post_id, social_pages.platform AS platform")
                              .order("publication_metrics.publication_id, publication_metrics.measured_on DESC")
    latest.group_by(&:post_id).transform_values { |metrics| Totals.new(**sums(metrics)) }
  end

  # { post_id => [Point, …] } in ordine di giorno, per i post indicati che hanno almeno una lettura.
  def self.series(post_ids)
    metrics = PublicationMetric.joins(publication: :social_page).where(publications: { post_id: post_ids })
                               .select("publication_metrics.*, publications.post_id AS post_id, social_pages.platform AS platform")
                               .order(:measured_on)
    metrics.group_by(&:post_id).transform_values do |of_post|
      last = {}
      of_post.group_by(&:measured_on).map do |day, of_day|
        of_day.each { |metric| last[metric.publication_id] = metric }
        by_platform = last.values.group_by(&:platform).transform_values { |of_platform| sums(of_platform).slice(*KINDS) }
        Point.new(day:, **sums(last.values), by_platform:)
      end
    end
  end

  def self.totals_of(point) = point && Totals.new(**point.to_h.except(:day, :by_platform))

  # I social che hanno letture nei punti, nell'ordine di SocialPage::PLATFORMS.
  def self.platforms(points)
    found = points.flat_map { |point| point.by_platform.keys }.uniq
    SocialPage::PLATFORMS.keys & found
  end

  # Le misure sommate sulle letture dei vari social. Reazioni e condivisioni contano solo le letture che le hanno.
  def self.sums(metrics)
    with_reactions = metrics.reject { |metric| metric.total_reactions.nil? }
    with_shares = metrics.reject { |metric| metric.total_shares.nil? }
    { views: metrics.sum(&:total_views), reach: metrics.sum(&:total_reach),
      reactions: (with_reactions.sum(&:total_reactions) if with_reactions.any?),
      reactions_by_type: with_reactions.map { |metric| reaction_types(metric) }.reduce({}) { |all, types| all.merge(types) { |_, a, b| a + b } },
      shares: (with_shares.sum(&:total_shares) if with_shares.any?),
      measured_at: metrics.map(&:measured_at).max }
  end
  private_class_method :sums

  # Il dettaglio per tipo delle reazioni di una lettura. Instagram ha solo i cuori e non dà un dettaglio: tutti i suoi
  # mi piace contano come cuori ("love"), anche nelle letture salvate prima.
  def self.reaction_types(metric)
    return metric.reactions_by_type.to_h unless metric.platform == "instagram"

    metric.total_reactions.to_i.positive? ? { "love" => metric.total_reactions } : {}
  end
  private_class_method :reaction_types

  # Quanto è cresciuta una misura (:views, :reach, :reactions o :shares) dall'ultimo giorno letto prima: [aumento, quel giorno],
  # oppure nil se c'è una lettura sola, se a una delle due manca la misura o se il totale è sceso
  # (post ripubblicato: i totali ripartono da zero).
  def self.change(points, kind)
    return if points.size < 2

    before, last = points.last(2)
    return if before.public_send(kind).nil? || last.public_send(kind).nil?

    diff = last.public_send(kind) - before.public_send(kind)
    [ diff, before.day ] if diff >= 0
  end
end
