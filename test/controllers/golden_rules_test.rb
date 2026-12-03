require "test_helper"

# Le regole d'oro: un file solo, letto da Claude e mostrato (in sola lettura) nella scheda di ogni organizzazione.
class GoldenRulesTest < ActionDispatch::IntegrationTest
  TITLES = [ "Positività", "Coerenza", "Freschezza: ogni post sorprende", "Branding: si vede sempre di chi è",
             "Engagement: dall'interesse all'adesione", "Autorevolezza: l'eccellenza, raccontata con stile",
             "Bellezza: sempre alta qualità" ].freeze

  test "sette regole numerate, ognuna con la sua sintesi e il testo completo" do
    rules = GoldenRules.rules
    assert_equal (1..7).to_a, rules.map(&:number)
    assert_equal TITLES, rules.map(&:title)
    rules.each do |rule|
      assert rule.summary.present?, "la regola #{rule.number} ha il suo «In breve»"
      assert rule.text.present?
      assert_not_includes rule.text, "In breve", "la sintesi non si ripete nel testo"
    end
    assert_match(/\AValgono sempre, per ogni organizzazione/, GoldenRules.intro)
  end

  test "nella scheda di ogni organizzazione, anche per chi la vede soltanto, senza modo di modificarle" do
    [ [ users(:michele), organizations(:creola) ], [ users(:michele), organizations(:san_michele) ],
      [ users(:ospite), organizations(:creola) ] ].each do |user, organization|
      sign_in user
      get organization_path(organization)
      assert_response :success
      assert_select "section.regole-doro" do
        assert_select "h2", "Le regole d'oro della comunicazione"
        assert_select "li.regola-doro", 7
        assert_select "li.regola-doro h3", TITLES.first
        assert_select "li.regola-doro p", GoldenRules.rules.first.summary
        assert_select "details .testo-markdown h4", 7
        assert_select "form, button, a[href*='modifica']", 0
      end
    end
  end
end
