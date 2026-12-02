require "test_helper"

# Le statistiche delle pagine social (follower, visualizzazioni…) lette da Facebook e salvate giorno per giorno.
class PageMetricsTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.local(2026, 12, 2, 16, 0)
    @page = social_pages(:facebook)
  end

  # Come risponde Facebook: ogni valore porta la fine del suo periodo (il giorno dopo, alle 8 UTC).
  def values(by_day) = by_day.map { |day, value| { "value" => value, "end_time" => "#{day + 1}T08:00:00+0000" } }

  def respond(daily: {}, weekly: {})
    @facebook.respond_to_batch(/period=day/, { "data" => daily.map { |name, by_day| { "name" => name, "period" => "day", "values" => values(by_day) } } })
    @facebook.respond_to_batch(/period=week/, { "data" => weekly.map { |name, by_day| { "name" => name, "period" => "week", "values" => values(by_day) } } })
  end

  test "la prima volta legge due anni di storico in una batch e salva un giorno per riga, fino a ieri" do
    nov30, dec1 = Date.new(2026, 11, 30), Date.new(2026, 12, 1)
    respond(daily: { "page_follows" => { nov30 => 49, dec1 => 50 }, "page_media_view" => { nov30 => 24, dec1 => 73 },
                     "page_total_media_view_unique" => { nov30 => 10, dec1 => 20 }, "page_post_engagements" => { dec1 => 5 },
                     "page_views_total" => { dec1 => 8 } },
            weekly: { "page_total_media_view_unique" => { dec1 => 271 } })

    assert PageMetrics.refresh(@page)

    paths = @facebook.batches.sole
    assert_equal 18, paths.size, "9 finestre di 90 giorni, giornaliera e settimanale"
    assert paths.all? { |path| path.start_with?("1234/insights?metric=") }
    assert_includes paths.first, "metric=page_follows,page_media_view,page_total_media_view_unique,page_post_engagements,page_views_total&period=day"
    assert_includes paths.second, "metric=page_total_media_view_unique&period=week"

    last = @page.page_metrics.find_by!(measured_on: dec1)
    assert_equal [ 50, 73, 20, 271, 5, 8 ], last.attributes.values_at(*SocialPageMetric::FIELDS.map(&:to_s))
    assert_equal [ 49, 24, 10, nil, nil, nil ], @page.page_metrics.find_by!(measured_on: nov30).attributes.values_at(*SocialPageMetric::FIELDS.map(&:to_s))
    assert_equal Time.current, @page.reload.page_metrics_read_at
  end

  test "una pagina letta da poco non si rilegge; dopo, solo gli ultimi giorni, correggendo quelli già salvati" do
    respond(daily: { "page_follows" => { Date.new(2026, 12, 1) => 50 } })
    PageMetrics.refresh(@page)
    assert_not PageMetrics.refresh(@page), "letta da meno di un'ora"
    assert_equal 1, @facebook.batches.size

    travel 1.day
    respond(daily: { "page_follows" => { Date.new(2026, 12, 1) => 51, Date.new(2026, 12, 2) => 52 } })
    assert PageMetrics.refresh(@page)
    assert_equal 2, @facebook.batches.last.size, "una finestra sola: dagli ultimi 7 giorni salvati a ieri"
    assert_includes @facebook.batches.last.first, "since=#{Date.new(2026, 11, 23).in_time_zone.to_i}"
    assert_equal [ 51, 52 ], @page.page_metrics.order(:measured_on).pluck(:followers)
  end

  test "non legge le pagine non abilitate, né quelle dei social senza statistiche di pagina, né quelle in pausa" do
    assert_not PageMetrics.refresh(social_pages(:instagram))
    @page.update!(enabled: "0")
    assert_not PageMetrics.refresh(@page.reload)
    social_pages(:san_michele_facebook).update_column(:metrics_paused_until, 10.minutes.from_now)
    assert_not PageMetrics.refresh(social_pages(:san_michele_facebook))
    assert_empty @facebook.batches
  end

  test "un errore di Facebook non blocca niente; «troppe chiamate» mette in pausa la pagina" do
    @facebook.respond_to_batch(/insights/, FacebookGraph::Error.new("Facebook: troppe chiamate", code: 4))
    assert PageMetrics.refresh(@page)
    assert_empty @page.page_metrics
    assert @page.reload.metrics_paused?
  end
end
