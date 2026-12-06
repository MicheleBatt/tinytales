require "test_helper"

# Che cosa è cambiato nel contesto dall'ultimo giro di proposte: un'informazione per Claude (bin/assistant novita).
class ContextChangesTest < ActiveSupport::TestCase
  Page = ContextSite::Page

  setup do
    @org = organizations(:creola)
    @folder = Pathname(Dir.mktmpdir("contesto"))
    @folder.join("pagine").mkpath
    @folder.join("pagine/chi-siamo.html").write("Chi siamo")
    @folder.join(".nascosto").write("x")
    @folder.join(".git").mkpath
    @folder.join(".git/config").write("x")
    @org.update_column(:context_urls, [ @folder.to_s ])
    @changes = ContextChanges.new(@org)
  end

  teardown do
    FileUtils.rm_rf(@folder)
    FileUtils.rm_rf(@changes.dir)
    ContextChanges.page_reader = ->(organization, url) { ContextSite.new(organization).page(url) }
  end

  test "cartella: la prima volta fa da riferimento, poi elenca file nuovi, cambiati e tolti (non quelli nascosti)" do
    assert_match "È la prima volta", @changes.report
    assert_match "Nessuna novità", @changes.report

    @folder.join("pagine/avviso-festa.html").write("Festa di Natale")
    @folder.join("pagine/chi-siamo.html").write("Chi siamo, da quarant'anni")
    @folder.join(".nascosto").write("cambiato")
    report = @changes.report
    assert_match "Sono informazioni per orientarti, non un elenco di post da fare", report
    assert_match "Nuovi:\n- #{@folder.realpath}/pagine/avviso-festa.html", report
    assert_match "Cambiati:\n- #{@folder.realpath}/pagine/chi-siamo.html", report
    assert_no_match(/nascosto|\.git/, report)

    @folder.join("pagine/chi-siamo.html").delete
    report = @changes.report
    assert_match "Tolti:\n- #{@folder.realpath}/pagine/chi-siamo.html", report
    assert_match "Nuovi:\n- #{@folder.realpath}/pagine/avviso-festa.html", report, "il riferimento non cambia finché un giro di proposte non lo segna"
  end

  test "il riferimento si aggiorna solo a fine giro, e solo se in quel giro le novità sono state guardate" do
    @changes.report
    @folder.join("nuovo.md").write("Novità")
    start = Time.current
    assert_not @changes.mark_seen!(start + 1.minute), "nessuno le ha guardate dopo l'inizio del giro"
    assert_match "nuovo.md", @changes.report
    assert @changes.mark_seen!(start - 1.second)
    assert_match "Nessuna novità", @changes.report
  end

  test "sito: le pagine raggiungibili, con le frasi nuove delle pagine cambiate e senza menu né piè di pagina" do
    @org.update_column(:context_urls, [ "https://www.scuola.example/" ])
    menu = "Scuola Esempio Home Chi siamo Blog"
    footer = "Via Roma 1 · Contatti"
    texts = { "https://www.scuola.example/" => "#{menu} Benvenuti nella nostra scuola. #{footer}",
              "https://www.scuola.example/blog" => "#{menu} Le ultime notizie. #{footer}",
              "https://www.scuola.example/chi-siamo" => "#{menu} La nostra storia. #{footer}" }
    links = { "https://www.scuola.example/" => texts.keys.drop(1) }
    ContextChanges.page_reader = ->(_org, url) { texts[url] && Page.new(url:, title: "Scuola", media: [], links: links.fetch(url, []), text: texts[url]) }
    assert_match "È la prima volta", @changes.report

    texts["https://www.scuola.example/blog/festa"] = "#{menu} Sabato la festa di Natale con i genitori. #{footer}"
    links["https://www.scuola.example/blog"] = [ "https://www.scuola.example/blog/festa" ]
    texts["https://www.scuola.example/chi-siamo"] = "#{menu} La nostra storia. Da quest'anno anche la prima media. #{footer}"
    report = @changes.report
    assert_match "- https://www.scuola.example/blog/festa: «Sabato la festa di Natale con i genitori.»", report
    assert_match "- https://www.scuola.example/chi-siamo: «Da quest'anno anche la prima media.", report
  end

  test "contesto misto: cartelle, file e siti insieme; un elemento in più fa ripartire il confronto" do
    brochure = Pathname(Dir.mktmpdir("brochure")).join("brochure.pdf").tap { |file| file.write("v1") }
    @org.update_column(:context_urls, [ @folder.to_s, brochure.to_s, "https://www.scuola.example/" ])
    ContextChanges.page_reader = ->(_org, url) { Page.new(url:, title: "Scuola", media: [], links: [], text: "Benvenuti") if url == "https://www.scuola.example/" }
    assert_match "È la prima volta", @changes.report

    brochure.write("versione 2, più lunga")
    @folder.join("pagine/orari.html").write("Orari")
    report = @changes.report
    assert_match "Cambiati:\n- #{brochure.realpath}", report
    assert_match "Nuovi:\n- #{@folder.realpath}/pagine/orari.html", report
    assert_no_match "www.scuola.example", report, "il sito non è cambiato"

    @org.update_column(:context_urls, [ @folder.to_s ])
    assert_match "È la prima volta", @changes.report, "il contesto è fatto di altro: si riparte"
  ensure
    FileUtils.rm_rf(brochure.dirname) if brochure
  end
end
