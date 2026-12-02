require "test_helper"

# Le statistiche delle pagine social nella scheda dell'organizzazione.
class SocialStatsTest < ActionDispatch::IntegrationTest
  setup do
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
    (0...14).each do |i|
      @page.page_metrics.create!(measured_on: Date.new(2026, 11, 18) + i, followers: 45 + i / 3, views: 20, reach: 5,
                                 reach_week: 60, engagements: 2, page_visits: 1)
    end
    @page.update_column(:page_metrics_read_at, Time.current) # già lette: niente Facebook nella pagina
  end

  test "nella scheda un blocco per pagina social, con i grafici del suo social, i suoi filtri e l'esportazione" do
    get organization_path(@creola)
    assert_response :success
    assert_select "[data-controller=stats-refresh][data-stats-refresh-url-value=?]", organization_social_stats_path(@creola)

    assert_select "turbo-frame##{dom_id(@page, :statistiche)}" do
      assert_select "form.filtri-statistiche[action=?][method=get]", organization_social_page_stats_path(@creola, @page)
      assert_select ".scelta-vista a[aria-pressed=true]", text: "3 mesi"
      assert_select ".scelta-vista a[href=?]", organization_social_page_stats_path(@creola, @page, q: { periodo: "365" })
      assert_select "input[type=date][name='q[dal]'][value='2026-09-03'][min='2026-11-18']", 1, "3 mesi fino all'ultimo giorno letto; si sceglie fra i giorni letti"
      assert_select "input[type=date][name='q[al]'][value='2026-12-01'][max='2026-12-01']"
      assert_select "button[type=button][data-controller=report-export][data-report-export-url-value=?]",
                    organization_social_page_stats_report_path(@creola, @page), text: /Esporta PDF/
      assert_select ".grafico-pagina", count: 5
      assert_select ".grafico-pagina svg.trend-chart", count: 5
      assert_select ".grafico-pagina", text: /Follower\s*49\s*\+4 nel periodo/
      assert_select ".grafico-pagina", text: /Visualizzazioni\s*280/
      assert_select ".grafico-classifica", text: /I post più visti/
    end
    assert_select "##{dom_id(social_pages(:instagram), :statistiche)} .vuoto", text: /Instagram non sono ancora disponibili/
  end

  test "i filtri di una pagina: periodo pronto o date scelte, solo per il suo blocco" do
    get organization_social_page_stats_path(@creola, @page, q: { periodo: "90", dal: "2026-11-25", al: "2026-11-28" })
    assert_response :success
    assert_select "turbo-frame##{dom_id(@page, :statistiche)}", 1
    assert_select ".grafici-periodo", text: "dal 25 novembre 2026 al 28 novembre 2026"
    assert_select ".scelta-vista a[aria-pressed=true]", count: 0, message: "date scelte: nessun periodo pronto"
    assert_select ".grafico-pagina", text: /Visualizzazioni\s*80/, message: "4 giorni da 20"
    assert_select ".grafico-pagina .grafico-nota", text: /Ogni punto è un giorno/

    get organization_social_page_stats_path(@creola, @page, q: { dal: "2026-11-28", al: "2026-11-25" })
    assert_select ".grafici-periodo", text: "dal 25 novembre 2026 al 28 novembre 2026", message: "date invertite: si scambiano"

    get organization_social_page_stats_path(@creola, @page, q: { dal: "2025-01-01", al: "2025-01-31" })
    assert_select ".vuoto", text: /Nessun dato in questo periodo/

    get organization_social_page_stats_path(@creola, social_pages(:san_michele_facebook))
    assert_response :not_found, "una pagina di un'altra organizzazione non si apre"
  end

  test "il PDF di una pagina con gli stessi filtri" do
    printed = nil
    PageStatsReport.printer = ->(html_path, pdf_path) { printed = File.read(html_path); File.write(pdf_path, "%PDF-finto") }
    get organization_social_page_stats_report_path(@creola, @page, q: { dal: "2026-11-25", al: "2026-11-28" })
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_equal "%PDF-finto", response.body
    assert_match "statistiche-facebook-scuola-dell-infanzia-santa-maria-goretti-2026-11-25-2026-11-28.pdf", response.headers["Content-Disposition"]
    assert_includes printed, "Dal 25 novembre 2026 al 28 novembre 2026"
    assert_includes printed, "I dati giorno per giorno"
    assert_equal 5, printed.scan('class="trend-chart"').size
    assert_equal 4, printed.scan(/<td>\w{3} 2\d nov 2026<\/td>/).size, "una riga per giorno"

    get organization_social_page_stats_report_path(@creola, @page, q: { dal: "2025-01-01", al: "2025-01-31" })
    assert_response :unprocessable_content
    assert_match "Nessuna statistica", response.parsed_body["error"]
  ensure
    PageStatsReport.printer = nil
  end

  test "gli ospiti le vedono; chi non è membro dell'organizzazione no" do
    sign_out :user
    sign_in users(:ospite)
    get organization_path(@creola)
    assert_select "##{dom_id(@page, :statistiche)} .grafico-pagina", count: 5
    get organization_social_stats_path(@creola), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :success

    sign_out :user
    sign_in users(:maestra) # editor di Creola, estranea alla San Michele
    get organization_posts_path(@creola) # prima una pagina normale: così il cookie dell'accesso è salvato
    get organization_social_stats_path(organizations(:san_michele)), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :not_found
  end

  test "aggiornate dal social, rimandano la sezione" do
    @page.update_column(:page_metrics_read_at, 2.hours.ago)
    get organization_social_stats_path(@creola), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :success
    assert_equal 1, @facebook.batches.size, "la pagina Facebook riletta; Instagram no"
    assert_select "turbo-stream[action=replace][target=statistiche-social]"
    assert_select "turbo-frame##{dom_id(@page, :statistiche)} .scelta-vista a[aria-pressed=true]", text: "3 mesi"
  end
end
