require "test_helper"

class PageStatsTest < ActiveSupport::TestCase
  setup do
    @page = social_pages(:facebook)
    @last = Date.new(2026, 12, 1)
    # 21 giorni: 10 visualizzazioni e 1 interazione al giorno, un follower in più ogni 7 giorni.
    (0...21).each do |i|
      day = @last - 20 + i
      @page.page_metrics.create!(measured_on: day, followers: 40 + i / 7, views: 10, reach: 4, reach_week: 100 + i,
                                 engagements: 1, page_visits: (2 if i.even?))
    end
  end

  test "follower giorno per giorno, con la crescita nel periodo" do
    stats = PageStats.new(@page, period: "30")
    assert_equal [ @last - 20, 40 ], stats.followers.first
    assert_equal 42, stats.followers_now
    assert_equal 2, stats.followers_change
  end

  test "le altre misure per settimane: la somma dei 7 giorni fino a ogni punto; le persone dal valore settimanale del social" do
    stats = PageStats.new(@page, period: "30")
    assert_equal [ [ @last - 14, 70 ], [ @last - 7, 70 ], [ @last, 70 ] ], stats.weekly(:views)
    assert_equal [ [ @last - 14, 106 ], [ @last - 7, 113 ], [ @last, 120 ] ], stats.weekly(:reach)
    assert_equal [ 8, 6, 8 ], stats.weekly(:page_visits).map(&:last), "i giorni senza valore non contano"
    assert_equal 210, stats.total(:views)
    assert_equal 120, stats.reach_last_week
  end

  test "una pagina con meno giorni di attività del periodo: un punto al giorno, non un punto solo settimanale" do
    other = social_pages(:instagram)
    (0...5).each { |i| other.page_metrics.create!(measured_on: @last - 4 + i, views: [ 0, 75, 121, 129, 261 ][i], reach: 10, engagements: 1) }
    other.page_metrics.create!(measured_on: @last - 60, views: 0, reach: 0, engagements: 0) # i giorni a zero prima dell'apertura
    stats = PageStats.new(other, period: "90")
    assert_equal 5, stats.days_count
    assert stats.daily?
    assert_equal [ 0, 75, 121, 129, 261 ], stats.series(:views).map(&:last)
    assert_in_delta 117.2, stats.daily_average(:views)
  end

  test "il periodo si sceglie fra quelli previsti; uno sconosciuto vale 3 mesi" do
    assert_equal "90", PageStats.period("mille")
    assert_equal "365", PageStats.period("365")
    stats = PageStats.new(@page, period: "30")
    assert_equal [ @last - 29, @last ], [ stats.first_day, stats.last_day ]
  end

  test "i post più visti fra quelli pubblicati sulla pagina nel periodo" do
    publication = publications(:open_day_facebook)
    PublicationMetric.record!(publication, views: 900, reach: 300, at: Time.zone.local(2026, 11, 20, 12))
    PublicationMetric.record!(publication, views: 931, reach: 322, at: Time.zone.local(2026, 11, 30, 12))

    assert_equal [ [ posts(:open_day), 931 ] ], PageStats.new(@page, period: "90").top_posts.map { |post, metric| [ post, metric.total_views ] }
    assert_empty PageStats.new(@page, period: "30").top_posts, "uscito il 26 ottobre: fuori dagli ultimi 30 giorni"
  end

  test "senza letture non c'è niente da mostrare" do
    stats = PageStats.new(social_pages(:san_michele_facebook))
    assert_not stats.any?
    assert_empty stats.followers
    assert_empty stats.weekly(:views)
    assert_empty stats.top_posts
  end

  test "si parte dal primo giorno con attività: prima Facebook inventa i follower di una pagina appena aperta" do
    page = social_pages(:san_michele_facebook)
    (1..5).each { |i| page.page_metrics.create!(measured_on: @last - 10 + i, followers: 3, views: 0, reach: 0, engagements: 0, page_visits: 0) }
    stats = PageStats.new(page, period: "30")
    assert stats.waiting?
    assert_not stats.data?

    page.page_metrics.create!(measured_on: @last, followers: 38, views: 120, reach: 40, engagements: 9, page_visits: 3)
    stats = PageStats.new(page, period: "30")
    assert_not stats.waiting?
    assert_equal [ [ @last, 38 ] ], stats.followers
    assert_equal [ [ @last, 120 ] ], stats.daily(:views)
    assert_equal @last, stats.earliest
  end

  test "con le date dei filtri: il periodo è quello scelto, fino all'ultimo giorno letto; fino a 31 giorni un punto al giorno" do
    stats = PageStats.new(@page, from: @last - 9, to: @last + 30)
    assert stats.custom?
    assert_equal [ @last - 9, @last, 10 ], [ stats.first_day, stats.last_day, stats.days_count ]
    assert stats.daily?
    assert_equal [ @last - 9, 10 ], stats.series(:views).first
    assert_equal 10, stats.series(:views).size
    assert_equal 100, stats.total(:views)
    assert_equal 10.0, stats.daily_average(:views)
    assert_equal 10.0, stats.engagement_rate, "1 interazione ogni 10 visualizzazioni"
    assert_equal 10, stats.rows.size
    assert_match(/\Adal 22 novembre 2026 al 1 dicembre 2026\z/, stats.period_label)
  end

  test "le date uguali a un periodo pronto valgono quel periodo; oltre 31 giorni di dati per settimane" do
    @page.page_metrics.create!(measured_on: @last - 40, followers: 39, views: 10, reach: 4, engagements: 1)
    preset = PageStats.new(@page, period: "90")
    same = PageStats.new(@page, period: "90", from: preset.first_day, to: preset.last_day)
    assert_not same.custom?
    assert_match(/\Aultimi 3 mesi \(dal/, same.period_label)
    assert_not same.daily?
    assert_equal stats_days = same.rows.map { |row| row[:day] }, same.weekly(:views).map(&:first)
    assert_equal 4, stats_days.size, "le 3 settimane con i dati più quella del 40° giorno prima"
  end
end
