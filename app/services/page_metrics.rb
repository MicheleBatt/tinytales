# Aggiorna nel database le statistiche delle pagine social (follower, visualizzazioni, persone raggiunte, interazioni,
# visite), leggendole dai social: lo chiede il browser dopo aver aperto la scheda dell'organizzazione (SocialStatsController).
#
# - La prima volta si legge lo storico che il social conserva, fino a HISTORY_DAYS giorni; poi solo i giorni nuovi,
#   più gli ultimi OVERLAP già salvati, che il social a volte corregge nei giorni successivi.
# - Il social dà i giorni completi, fino a ieri: una pagina letta da meno di FRESH_FOR non si rilegge.
# - Vicino ai limiti di chiamate vale lo stesso freno delle statistiche dei post (PostMetrics.brake).
# Non solleva mai errori: chi lo usa mostra i numeri salvati, e i problemi finiscono nel log.
class PageMetrics
  FRESH_FOR = 1.hour
  HISTORY_DAYS = 730
  OVERLAP = 7

  # true se la pagina è stata letta dal social.
  def self.refresh(page, now: Time.current)
    return false unless page.connected? && SocialMetrics.page_stats?(page) && !page.metrics_paused?(now)
    return false if page.page_metrics_read_at && page.page_metrics_read_at > now - FRESH_FOR

    yesterday = PublicationMetric.day_of(now) - 1
    last = page.page_metrics.maximum(:measured_on)
    from = [ last ? last - OVERLAP : yesterday - HISTORY_DAYS + 1, yesterday - HISTORY_DAYS + 1 ].max
    result = SocialMetrics.for(page).read_page(from:, to: yesterday)

    rows = result.readings.map do |day, values|
      { social_page_id: page.id, measured_on: day, **SocialPageMetric::FIELDS.index_with { |field| values[field] } }
    end
    SocialPageMetric.upsert_all(rows, unique_by: %i[social_page_id measured_on], update_only: SocialPageMetric::FIELDS) if rows.any?
    page.update_column(:page_metrics_read_at, now)

    PostMetrics.brake(page, result, now:)
    result.errors.each { |error| Rails.logger.warn("[statistiche pagina #{page.platform_label}] #{error}") }
    true
  rescue StandardError => error
    Rails.logger.error("[statistiche pagina #{page.platform_label}] lettura non riuscita: #{error.class}: #{error.message}")
    false
  end
end
