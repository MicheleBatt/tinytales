require "test_helper"

# «✦ Analizza il contesto con Claude»: Claude scrive il profilo comunicativo, l'app lo salva nell'organizzazione.
class OrganizationAnalysesTest < ActionDispatch::IntegrationTest
  PROFILE = "# Profilo comunicativo\n\n## In breve\n#{'Una scuola cristiana dal tono sobrio e caldo. ' * 10}\n\n" \
            "## Tono di voce\n- sobrio\n- **caldo**\n"

  # Al posto di Claude Code: lavora un po', scrive (o no) il profilo e chiude.
  class FakeRunner
    cattr_accessor :profile, :error, :last

    def initialize(analysis)
      @analysis = analysis
      self.class.last = analysis
    end

    def run(_message = nil, attachments: [])
      yield({ type: "activity", text: "Fotografo una pagina del sito" })
      yield({ type: "delta", text: "Guardo il sito.\nFatto: profilo scritto.\n" })
      @analysis.outbox.join("profilo.md").write(profile) if profile
      yield({ type: "done", error: })
    end

    def stop; end
  end

  setup do
    @original = OrganizationAnalysesController.runner_class
    OrganizationAnalysesController.runner_class = FakeRunner
    FakeRunner.profile = PROFILE
    FakeRunner.error = nil
    @creola = organizations(:creola)
  end

  teardown { OrganizationAnalysesController.runner_class = @original }

  # L'avvio risponde con l'indirizzo degli eventi; gli eventi si leggono da lì (nei test il lavoro è già finito).
  def events
    body = response.parsed_body
    if body["events"].is_a?(String)
      get body["events"], params: { da: 0 }
      body = response.parsed_body
    end
    body["events"]
  end

  test "salva il profilo scritto da Claude, trasmette l'avanzamento e cancella la cartella di lavoro" do
    travel_to Time.zone.local(2026, 11, 30, 16) do
      post organization_analysis_path(@creola)
    end
    assert_response :success
    assert_includes events, { "type" => "activity", "text" => "Fotografo una pagina del sito" }
    assert_includes events, { "type" => "status", "text" => "Guardo il sito." }
    assert_equal({ "type" => "done", "summary" => "Fatto: profilo scritto.", "error" => nil, "saved" => true }, events.last)
    @creola.reload
    assert_equal PROFILE.strip, @creola.communication_profile
    assert_equal Time.zone.local(2026, 11, 30, 16), @creola.profile_analyzed_at
    assert_not ContextAnalysis::ROOT.join(FakeRunner.last.token).exist?, "la cartella di lavoro non resta"
  end

  test "senza profilo, o con un profilo troppo breve, non salva niente e lo dice" do
    FakeRunner.profile = nil
    post organization_analysis_path(@creola)
    assert_equal false, events.last["saved"]
    assert_match "non ha salvato il profilo", events.last["error"]

    FakeRunner.profile = "# Troppo poco"
    FakeRunner.error = "tempo scaduto"
    post organization_analysis_path(@creola)
    assert_match(/tempo scaduto · il profilo è troppo breve/, events.last["error"])
    assert_nil @creola.reload.communication_profile
  end

  test "serve un contesto, e un'organizzazione eliminata non si analizza" do
    organizations(:san_michele).update_column(:context_url, nil)
    post organization_analysis_path(organizations(:san_michele))
    assert_response :unprocessable_content
    assert_match "serve un contesto", response.parsed_body["error"]

    @creola.soft_delete!
    post organization_analysis_path(@creola)
    assert_response :not_found
  end

  test "la scheda mostra il profilo e il bottone per rifare l'analisi; nel form si corregge" do
    get organization_path(@creola)
    assert_select ".profilo-comunicativo button.bottone-claude", text: /Analizza il contesto con Claude/
    assert_select ".profilo-comunicativo dialog[data-context-analysis-target=dialog]"
    assert_select "section.profilo-comunicativo[data-context-analysis-url-value=?]", organization_analysis_path(@creola)

    @creola.update_columns(communication_profile: "## Tono\n- **sobrio** <script>x</script>", profile_analyzed_at: Time.current)
    get organization_path(@creola)
    assert_select ".profilo-comunicativo button.bottone-claude", text: /Rifai l'analisi del contesto/
    assert_select ".testo-markdown h4", text: "Tono"
    assert_select ".testo-markdown li strong", text: "sobrio"
    assert_select ".testo-markdown script", count: 0

    patch organization_path(@creola), params: { organization: { name: @creola.name, communication_profile: "## Tono\nCaldo." } }
    assert_redirected_to organization_path(@creola)
    assert_equal "## Tono\nCaldo.", @creola.reload.communication_profile

    organizations(:san_michele).update_column(:context_url, nil)
    get organization_path(organizations(:san_michele))
    assert_select ".profilo-comunicativo button.bottone-claude", count: 0
    assert_select ".profilo-comunicativo .vuoto", text: /serve un contesto/
  end
end
