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

  test "nella pagina di un post «Esporta PDF» sta con Modifica ed Elimina e chiede la sua scheda" do
    post = posts(:mensa)
    get organization_post_path(organizations(:creola), post)
    assert_select ".azioni-post button.bottone-esporta[type=button][data-controller=report-export]" \
                  "[data-action='report-export#download'][data-report-export-url-value=?]", pdf_organization_post_path(organizations(:creola), post)
    assert_select ".azioni-post button.bottone-esporta:not([form])"
    buttons = css_select(".azioni-post > .bottone, .azioni-post > form .bottone").map { |b| b.text.strip }
    assert_equal buttons.index("Modifica") - 1, buttons.index("⤓ Esporta PDF")
  end

  test "anche l'ospite esporta la scheda in PDF, senza gli altri bottoni" do
    sign_in users(:ospite)
    get organization_post_path(organizations(:creola), posts(:mensa))
    assert_select ".azioni-post .bottone", 1
    assert_select ".azioni-post button.bottone-esporta", text: "⤓ Esporta PDF"
    get pdf_organization_post_path(organizations(:creola), posts(:mensa))
    assert_response :success
  end

  test "il PDF di un post è solo la sua scheda: niente frontespizio, premessa e indice, un solo passaggio" do
    get pdf_organization_post_path(organizations(:creola), posts(:mensa))
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_match(/attachment; filename="post-la-nostra-mensa-2026-11-16.pdf"/, response.headers["Content-Disposition"])
    assert_equal 1, @printed.size
    html = @printed.last
    assert_equal 1, html.scan('<section class="scheda"').size
    assert_includes html, "La nostra mensa"
    %w[copertina premessa indice].each { |part| assert_not_includes html, %(id="#{part}") }
    assert_not_includes html, %(class="copertina")
    assert_not_includes html, "Scheda 1 di 1"
    assert_includes html, "Post · Scuola dell'Infanzia Santa Maria Goretti · situazione al 16/11/2026 10.00"
    assert_not_includes html, "Open Day di novembre", "solo il post scelto"
  end

  test "il PDF di una storia si chiama storia-…" do
    story = organizations(:creola).posts.create!(kind: "story", title: "Ricordiamo la festa", user: users(:michele),
                                                 social_pages: [ social_pages(:facebook) ])
    get pdf_organization_post_path(organizations(:creola), story)
    assert_match(/filename="storia-ricordiamo-la-festa-2026-11-16.pdf"/, response.headers["Content-Disposition"])
    assert_includes @printed.last, "Storia · "
    story.update!(title: "Storia della festa")
    get pdf_organization_post_path(organizations(:creola), story)
    assert_match(/filename="storia-della-festa-2026-11-16.pdf"/, response.headers["Content-Disposition"], "niente «storia-storia-…»")
  end

  test "se il PDF non si può fare, arriva un errore leggibile" do
    PostsReport.printer = ->(_html, _pdf) { raise PostsReport::Error, "Chrome non è stato trovato." }
    get report_organization_posts_path(organizations(:creola))
    assert_response :internal_server_error
    assert_equal "Chrome non è stato trovato.", response.parsed_body["error"]
  end
end
