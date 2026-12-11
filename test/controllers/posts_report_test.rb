require "test_helper"

class PostsReportControllerTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 11, 16, 10, 0)
    @printed = []
    PostsReport.printer = lambda do |html_path, pdf_path|
      @printed << File.read(html_path)
      File.write(pdf_path, "%PDF-1.4 finto")
    end
    PostsReport.text_of = ->(_pdf) { [] }
  end

  teardown do
    PostsReport.printer = nil
    PostsReport.text_of = nil
  end

  test "l'elenco dei post ha «Esporta PDF» a destra della musicoteca, collegato al form dei filtri" do
    get organization_posts_path(organizations(:creola))
    buttons = css_select(".azioni-testa .bottone").map { |b| b.text.strip }
    assert_equal buttons.index("♪ Musicoteca") + 1, buttons.index("⤓ Esporta PDF")
    assert_select "button.bottone-esporta[type=button][form=filtri-post][data-controller=report-export]" \
                  "[data-action='report-export#download'][data-report-export-url-value=?]", report_organization_posts_path(organizations(:creola))
    assert_select "form#filtri-post input[type=submit][value=Filtra]"
  end

  test "una storia su Facebook avvisa, sotto le statistiche e sotto i grafici, che Facebook non conteggia le visualizzazioni" do
    story = organizations(:creola).posts.create!(kind: "story", title: "Ricordiamo la festa", user: users(:michele),
                                                 social_pages: [ social_pages(:facebook) ], publish_at: 1.day.ago)
    story.media.attach(io: file_fixture("sample.jpg").open, filename: "festa.jpg", content_type: "image/jpeg")
    story.update_columns(status: "published")
    PublicationMetric.create!(publication: story.publications.first, measured_on: Date.current, measured_at: Time.current, remote_id: "1",
                              total_views: 0, total_reach: 0, total_reactions: 2, total_shares: 0)

    get report_organization_posts_path(organizations(:creola))
    assert_equal 2, @printed.last.scan("Facebook non conteggia le visualizzazioni").size
    story_page = @printed.last.split('<section class="scheda"').find { |part| part.include?("Facebook non conteggia") }
    assert_not_includes story_page, "Ogni punto è il totale", "la nota sui totali non c'è sotto i grafici della storia"
  end

  test "un post senza allegati lo dice nella sua pagina del report" do
    get report_organization_posts_path(organizations(:creola))
    assert_includes @printed.last, "Nessuna immagine o video al momento allegati"
  end

  test "il report si scarica come PDF, con tutti i post" do
    get report_organization_posts_path(organizations(:creola))
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_match(/attachment; filename="report-post-scuola-dell-infanzia-santa-maria-goretti-2026-11-16.pdf"/, response.headers["Content-Disposition"])
    assert_equal "%PDF-1.4 finto", response.body
    %w[Open\ Day\ di\ novembre Promemoria\ Open\ Day La\ nostra\ mensa Festa\ di\ Natale].each { |title| assert_includes @printed.last, title }
    assert_includes @printed.last, "nessuno: tutti i post presenti"
  end

  test "il report segue i filtri dell'elenco e li riporta nel frontespizio" do
    get report_organization_posts_path(organizations(:creola)), params: { q: { status_eq: "draft", publish_at_lteq: "2026-11-12" } }
    assert_response :success
    html = @printed.last
    assert_includes html, "La nostra mensa"
    assert_not_includes html, "Festa di Natale", "senza data: escluso dal filtro «al»"
    assert_not_includes html, "Promemoria Open Day"
    assert_includes html, "stato: bozza · al giovedì 12 novembre 2026"
  end

  test "se il PDF non si può fare, arriva un errore leggibile" do
    PostsReport.printer = ->(_html, _pdf) { raise PostsReport::Error, "Chrome non è stato trovato." }
    get report_organization_posts_path(organizations(:creola))
    assert_response :internal_server_error
    assert_equal "Chrome non è stato trovato.", response.parsed_body["error"]
  end
end
