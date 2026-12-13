# Le misure dei piani editoriali su una pagina social in un periodo di giorni, dai numeri che l'app ha già letto.
#
# - followers: i follower all'ultimo giorno letto del periodo.
# - page_views, page_reach, page_engagements, page_visits: la media al giorno nel periodo (sui giorni letti). La media,
#   e non il totale, perché si confronta anche un piano ancora a metà con un periodo intero; e perché le persone
#   raggiunte di giorni diversi non si sommano (la stessa persona conterebbe più volte).
# - content_views, content_reach, content_reactions, content_shares: la media per contenuto pubblicato sulla pagina
#   nel periodo, con i totali all'ultima lettura di ciascuno. Restano fuori i contenuti senza quella misura
#   (reazioni e condivisioni prima del 26/11/2026) e le storie di Facebook per visualizzazioni e persone raggiunte,
#   che Facebook dà sempre a 0.
#
# Ogni misura è nil se nel periodo non c'è nessun numero da usare.
module PlanMeasure
  PAGE_FIELDS = { "followers" => :followers, "page_views" => :views, "page_reach" => :reach,
                  "page_engagements" => :engagements, "page_visits" => :page_visits }.freeze
  CONTENT_FIELDS = { "content_views" => :total_views, "content_reach" => :total_reach,
                     "content_reactions" => :total_reactions, "content_shares" => :total_shares }.freeze
  # Le misure dei contenuti che le storie di Facebook non danno davvero.
  FACEBOOK_STORY_BLIND = %w[content_views content_reach].freeze

  module_function

  def value(page, metric, period)
    return if period.nil? || period.first > period.last

    if (field = PAGE_FIELDS[metric])
      readings = page.page_metrics.where(measured_on: period).where.not(field => nil).order(:measured_on)
      return readings.last&.followers if metric == "followers"

      average(readings.pluck(field))
    else
      average(content_values(page, metric, period))
    end
  end

  # Il social ha mai dato questo numero per la pagina? Se no, la misura non si può usare come obiettivo.
  def available?(page, metric)
    field = PAGE_FIELDS[metric]
    field ? page.page_metrics.where.not(field => nil).exists? : true
  end

  def content_values(page, metric, period)
    field = CONTENT_FIELDS.fetch(metric)
    publications = Publication.joins(:post).where(social_page: page, posts: { status: "published" })
                              .where(posts: { publish_at: period.first.beginning_of_day..period.last.end_of_day })
                              .where.not(remote_id: nil)
    publications = publications.where.not(posts: { kind: "story" }) if page.platform == "facebook" && FACEBOOK_STORY_BLIND.include?(metric)
    PublicationMetric.where(publication_id: publications.select(:id))
                     .select("DISTINCT ON (publication_id) *").order(:publication_id, measured_on: :desc)
                     .filter_map { |metric_row| metric_row.public_send(field) }
  end

  def average(values)
    (values.sum.to_d / values.size).round(2) if values.any?
  end
end
