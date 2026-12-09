require "test_helper"

# Come Claude crea immagini e video: le regole d'oro messe in pratica, nella scheda di ogni organizzazione,
# con il testo intero ricavato dagli stessi file che legge Claude.
class AssistantGuideTest < ActionDispatch::IntegrationTest
  test "nella scheda di ogni organizzazione, dopo le regole d'oro, anche per chi la vede soltanto" do
    [ [ users(:michele), organizations(:creola) ], [ users(:michele), organizations(:san_michele) ],
      [ users(:ospite), organizations(:creola) ] ].each do |user, organization|
      sign_in user
      get organization_path(organization)
      assert_response :success
      assert response.body.index("regole-doro-titolo") < response.body.index("come-crea-titolo")
      assert_select "section.come-crea" do
        assert_select "h2", "Come Claude crea immagini e video"
        assert_select "h3.come-crea-titoletto", 4
        assert_select "h3.come-crea-titoletto", "Ogni scelta è voluta: niente inerzia"
        assert_select ".regola-doro h3", "Un'invenzione per ogni grafica"
        assert_select "ol li.regola-doro", 6, "i sei passi di una grafica"
        assert_select "ul.linguaggi-video li.regola-doro", VideoLanguages.languages.size
        assert_select "ul.linguaggi-video h3", VideoLanguages.names.first
        assert_select "ul.linguaggi-video p", VideoLanguages.languages.first.summary
        assert_select "ul.linguaggi-video li button[data-controller=demo-video][data-lightbox-type=video][data-lightbox-group=linguaggi-video] video[muted][loop][playsinline][poster]", VideoLanguages.languages.size, "un esempio per linguaggio"
        assert_select "details .testo-markdown h4", AssistantGuide::SECTIONS.size
        assert_select "details .testo-markdown h5", "I principi della bellezza"
        assert_select "details .testo-markdown pre code", minimum: 1
        assert_select "form, a[href*='modifica'], button:not(.esempio-video)", 0, "solo da leggere: gli unici bottoni avviano gli esempi"
      end
      assert_includes response.body, ERB::Util.html_escape(organization.name)
    end
  end

  test "il testo intero: le sezioni delle istruzioni, con i linguaggi e senza segnaposto" do
    sections = AssistantGuide.sections
    assert_equal AssistantGuide::SECTIONS, sections.map(&:title)
    sections.each do |section|
      assert section.text.present?
      assert_no_match(/%\{\w+\}/, section.text, "#{section.title}: nessun segnaposto")
      assert_no_match(/^## /, section.text, "#{section.title}: si ferma alla sezione successiva")
    end
    video = sections.last.text
    assert_includes video, "### I linguaggi video\n\n#{VideoLanguages.intro}"
    assert_equal VideoLanguages.names, video.scan(/^### (.+)$/).flatten & VideoLanguages.names, "nell'ordine del file"
    assert_includes video, "bin/assistant video CARTELLA_DI_LAVORO/_video-festa.json"
    assert_includes sections.first.text, "circa il 25% della larghezza", "il %% del modello diventa %"
  end
end
