require "test_helper"

# Le statistiche in testo per Claude (bin/assistant statistiche): pagine, contenuti e avvertenze sui dati.
class StatsDigestTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.parse("2026-11-20 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
  end

  def digest(organization = @creola) = StatsDigest.new(organization).to_s

  test "per ogni pagina: i follower di oggi e di qualche settimana fa, e una riga per settimana" do
    (Date.new(2026, 10, 20)..Date.new(2026, 11, 19)).each_with_index do |day, i|
      @page.page_metrics.create!(measured_on: day, followers: 100 + i, views: 10, reach: 5, reach_week: 20, engagements: 1, page_visits: 2)
    end

    text = digest
    assert_includes text, "## Pagina Facebook: #{@page.name}"
    assert_includes text, "Follower: 130 il 19/11/2026 (123 una settimana fa, 102 4 settimane fa)"
    assert_includes text, "| settimana | follower a fine settimana | visualizzazioni | persone raggiunte | interazioni | visite alla pagina |"
    assert_includes text, "| 13/11/2026–19/11/2026 | 130 | 70 | 20 | 7 | 14 |", "persone raggiunte: quelle della settimana secondo il social"
    assert_includes text, "## Pagina Instagram: #{social_pages(:instagram).name} (non abilitata alla pubblicazione)\nNessuna statistica della pagina letta finora."
  end

  test "i contenuti pubblicati: giorno e ora, social, formato, giorni passati e totali dell'ultima lettura" do
    publication = publications(:open_day_facebook)
    publication.metrics.create!(measured_at: 10.days.ago, remote_id: "1", total_views: 50, total_reach: 20, total_reactions: 1, total_shares: 0)
    publication.metrics.create!(measured_at: 1.hour.ago, remote_id: "1", total_views: 300, total_reach: 120, total_reactions: 9, total_shares: 4)
    posts(:open_day).media.attach(io: file_fixture("sample.jpg").open, filename: "a.jpg", content_type: "image/jpeg")

    text = digest
    assert_includes text, "| #{posts(:open_day).id} | lun 26/10/2026 10:51 | Facebook | foto (1 foto) | 25 | Open Day di novembre | 300 | 120 | 9 | 4 |"
    assert_not_includes text, posts(:mensa).title, "le bozze no"
    assert_not_includes text, posts(:recita_san_michele).title, "né i contenuti di altre organizzazioni"
  end

  test "un contenuto senza letture ha i trattini, e le avvertenze dicono quali numeri non si possono usare" do
    text = digest
    assert_match(/\| Open Day di novembre \| — \| — \| — \| — \|/, text)
    assert_includes text, "Storie di Facebook: Facebook dà sempre 0 visualizzazioni e 0 persone raggiunte"
    assert_includes text, "Reazioni e condivisioni dei post mancano (—)"
  end

  test "il formato come lo vede chi segue: storia, carosello e reel su Instagram, album e video su Facebook" do
    digest = StatsDigest.new(@creola)
    post = @creola.posts.create!(title: "Prova", body: "x", user: users(:michele))
    2.times { |i| post.media.attach(io: file_fixture("sample.jpg").open, filename: "#{i}.jpg", content_type: "image/jpeg") }
    instagram = Publication.new(post:, social_page: social_pages(:instagram))
    facebook = Publication.new(post:, social_page: @page)
    assert_equal "carosello (2 foto)", digest.send(:format_label, post, instagram)
    assert_equal "album (2 foto)", digest.send(:format_label, post, facebook)

    video = @creola.posts.create!(title: "Video", body: "x", user: users(:michele))
    video.media.attach(io: file_fixture("sample.jpg").open, filename: "v.mp4", content_type: "video/mp4", identify: false)
    assert_equal "reel (1 video)", digest.send(:format_label, video, Publication.new(post: video, social_page: social_pages(:instagram)))
    assert_equal "video (1 video)", digest.send(:format_label, video, Publication.new(post: video, social_page: @page))

    story = @creola.posts.create!(kind: "story", title: "Storia", user: users(:michele))
    story.media.attach(io: file_fixture("sample.jpg").open, filename: "s.jpg", content_type: "image/jpeg")
    assert_equal "storia (1 foto)", digest.send(:format_label, story, Publication.new(post: story, social_page: @page))
  end
end
