require "test_helper"

# I grafici di un post: con un social solo una linea del suo colore, con più social il totale e una linea per social,
# e una legenda.
class PostStatsChartTest < ActionView::TestCase
  include PostStatsHelper

  def point(day, views, by_platform)
    PostStats::Point.new(day:, views:, reach: nil, reactions: nil, reactions_by_type: {}, shares: nil, measured_at: nil,
                         by_platform: by_platform.transform_values { |v| { views: v, reach: nil, reactions: nil, shares: nil } })
  end

  test "un social solo: una linea del suo colore, e la legenda dice quale" do
    points = [ point(Date.new(2026, 12, 1), 10, "instagram" => 10), point(Date.new(2026, 12, 2), 20, "instagram" => 20) ]
    assert_equal [ "#B5399F" ], Nokogiri::XML(stats_chart(points, :views, width: 500, height: 150)).css("path.tc-line").map { |p| p["stroke"] }
    assert_dom_equal %(<ul class="grafici-legenda" aria-label="Legenda dei grafici"><li><span class="legenda-linea" style="background: #B5399F"></span>Instagram</li></ul>),
                     stats_legend(points)
  end

  test "più social: il totale grigio e una linea per social; la legenda li elenca tutti" do
    points = [ point(Date.new(2026, 12, 1), 10, "facebook" => 10),
               point(Date.new(2026, 12, 2), 35, "facebook" => 20, "instagram" => 15) ]
    strokes = Nokogiri::XML(stats_chart(points, :views, width: 500, height: 150)).css("path.tc-line").map { |p| p["stroke"] }
    assert_equal %w[#3D4455 #1B5FD1], strokes, "Instagram ha una lettura sola: solo il pallino, niente linea"
    assert_equal %w[Totale Facebook Instagram], Nokogiri::HTML(stats_legend(points)).css("li").map(&:text)
  end
end
