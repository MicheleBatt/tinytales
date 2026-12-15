require "test_helper"

# La pagina «Piani editoriali»: piano aperto con l'andamento, preparazione, annullamento, archivio e permessi.
class EditorialPlansControllerTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.parse("2026-12-11 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
  end

  test "senza piani: la guida alle sei tappe, «Prepara un nuovo piano» e l'archivio vuoto; il link nella testata" do
    get organization_editorial_plans_path(@creola)
    assert_response :success
    assert_select "a.link-pagina-attiva", "Piani editoriali"
    assert_select ".guida-piani h2", "Nessun piano in corso"
    assert_select ".guida-piani ol li", 6
    assert_select "form[action=?] button", organization_editorial_plans_path(@creola), text: "Prepara un nuovo piano"
    assert_select ".vuoto", /Ancora nessun piano concluso o annullato/
  end

  test "«Prepara un nuovo piano» lo crea in preparazione e lo apre; finché è aperto non se ne prepara un altro" do
    assert_difference -> { @creola.editorial_plans.count } do
      post organization_editorial_plans_path(@creola)
    end
    plan = @creola.editorial_plans.last
    assert plan.preparing?
    assert_equal users(:michele), plan.user
    assert_equal "Piano editoriale di dicembre 2026", plan.title
    assert_redirected_to organization_editorial_plan_path(@creola, plan)
    follow_redirect!
    assert_select "h1 .pill", "In preparazione"
    assert_select ".tappe-piano li", 6
    assert_select ".tappe-piano li.tappa-attuale", /Diagnosi/
    assert_select "aside.assistente[data-assistant-plan-id-value=?]", plan.id.to_s
    assert_select ".spunto", "Iniziamo: fai la diagnosi"
    assert_select ".proposta-in-arrivo"

    assert_no_difference -> { EditorialPlan.count } do
      post organization_editorial_plans_path(@creola)
    end
    assert_redirected_to organization_editorial_plans_path(@creola)
    follow_redirect!
    assert_select ".avviso", /già un piano in preparazione o in corso/
    assert_select "form[action=?]", organization_editorial_plans_path(@creola), count: 0
    assert_select ".piano-aperto a", "Continua la preparazione"
  end

  test "un piano in corso mostra obiettivi, partenza, oggi e strada fatta, anche nella scheda dell'organizzazione" do
    plan = @creola.editorial_plans.create!(title: "Inverno", starts_on: Date.new(2026, 12, 9), ends_on: Date.new(2026, 12, 22),
                                           document: "## Strategia\nRaccontare la scuola **ogni settimana**.",
                                           deviations: "- Niente video: lo ha chiesto la persona.")
    plan.goals.create!(social_page: @page, metric: "followers", target: 60, rationale: "Dodici in più in due settimane")
    plan.slots.create!(publish_at: Time.zone.parse("2026-12-10 18:00"), format: "foto", platforms: %w[facebook], idea: "La mensa")
    @page.page_metrics.create!(measured_on: Date.new(2026, 12, 1), followers: 48)
    plan.approve!(Time.zone.parse("2026-12-08 18:00")) # approvato il giorno prima dell'inizio
    @page.page_metrics.create!(measured_on: Date.new(2026, 12, 10), followers: 54)

    get organization_editorial_plans_path(@creola)
    assert_select ".piano-aperto h2 .pill", "In corso"
    assert_select ".piano-periodo", /dal 9 dicembre 2026 al 22 dicembre 2026 · 14 giorni.*3 giorni trascorsi/m
    assert_select ".tabella-obiettivi tbody tr", 1 do
      assert_select "td", /Follower/
      assert_select "td.numero", "48"
      assert_select "td.numero", "54"
      assert_select ".barra-obiettivo span[style=?]", "width: 50%"
      assert_select ".obiettivo-motivo", "Dodici in più in due settimane"
    end

    get organization_editorial_plan_path(@creola, plan)
    assert_select "h2", "Obiettivi e andamento"
    assert_select ".testo-markdown strong", "ogni settimana"
    assert_select "h2", "Scelte che si discostano dalla raccomandazione di Claude"

    get organization_path(@creola)
    assert_select ".riquadro-piano .pill", "In corso"
    assert_select ".riquadro-piano a", "Inverno"
  end

  test "annullare un piano lo porta nell'archivio, e se ne può preparare un altro" do
    plan = @creola.editorial_plans.create!(title: "Da annullare")
    patch cancel_organization_editorial_plan_path(@creola, plan)
    assert_redirected_to organization_editorial_plans_path(@creola)
    assert plan.reload.cancelled?
    follow_redirect!
    assert_select ".elenco-piani li", 1 do
      assert_select "a", "Da annullare"
      assert_select ".pill", "Annullato"
    end
    assert_select "form[action=?] button", organization_editorial_plans_path(@creola), text: "Prepara un nuovo piano"
  end

  test "l'ospite vede i piani ma non li prepara né li annulla; chi non è membro non li vede" do
    plan = @creola.editorial_plans.create!(title: "Visibile")
    sign_out :user
    sign_in users(:ospite)
    get organization_editorial_plans_path(@creola)
    assert_response :success
    assert_select "form[action=?]", organization_editorial_plans_path(@creola), count: 0
    get organization_editorial_plan_path(@creola, plan)
    assert_select "form[action=?]", cancel_organization_editorial_plan_path(@creola, plan), count: 0
    patch cancel_organization_editorial_plan_path(@creola, plan)
    assert plan.reload.preparing?

    sign_out :user
    sign_in users(:maestra)
    patch cancel_organization_editorial_plan_path(@creola, plan)
    assert plan.reload.cancelled?, "l'editor sì"

    sign_out :user
    sign_in users(:maestra)
    get organization_editorial_plans_path(organizations(:san_michele))
    assert_response :not_found
  end
end

# La conversazione guidata con Claude nella pagina del piano: la chat dei post, legata al piano.
class EditorialPlanConversationTest < ActionDispatch::IntegrationTest
  class FakePlanRunner
    cattr_accessor :last
    cattr_accessor :reply, default: "Diagnosi fatta.\n```tappa\n2\n```"
    cattr_accessor :file
    attr_reader :conversation

    def initialize(conversation, form_state: {}, internet: false)
      @conversation = conversation
      self.class.last = self
    end

    def run(_message, attachments: [])
      @conversation.outbox.join("piano.json").write(file) if file
      yield({ type: "delta", text: reply })
      yield({ type: "done", error: nil })
    end

    def stop; end
  end

  setup do
    travel_to Time.zone.parse("2026-12-11 10:00")
    @creola = organizations(:creola)
    @plan = @creola.editorial_plans.create!(title: "In preparazione")
    @original = AssistantMessagesController.plan_runner_class
    AssistantMessagesController.plan_runner_class = FakePlanRunner
    FakePlanRunner.file = nil
    FakePlanRunner.reply = "Diagnosi fatta.\n```tappa\n2\n```"
    @token = SecureRandom.uuid
  end

  teardown do
    AssistantMessagesController.plan_runner_class = @original
    AssistantConversation.find_each { |c| FileUtils.rm_rf(c.outbox) }
  end

  test "il messaggio va al Claude del piano; la tappa avanza e il frame della proposta si aggiorna" do
    post organization_assistant_messages_path(@creola), params: { token: @token, plan_id: @plan.id, message: "Iniziamo: fai la diagnosi" }
    assert_response :success
    conversation = @plan.reload.assistant_conversation
    assert_equal @token, conversation.token
    assert_equal conversation, FakePlanRunner.last.conversation
    assert_equal 2, @plan.stage
    assert_equal "Diagnosi fatta.", conversation.messages.last.content, "senza il blocco della tappa"

    get organization_editorial_plan_path(@creola, @plan), headers: { "Turbo-Frame" => "piano-preparazione" }
    assert_select "turbo-frame#piano-preparazione .tappe-piano li.tappa-attuale", /Fatti e risorse/
    assert_select ".con-assistente", 0, "nel frame solo la parte che cambia"

    get organization_editorial_plan_path(@creola, @plan)
    assert_select ".msg-assistant[data-raw=?]", "Diagnosi fatta."
    assert_select ".assistente-intro[hidden]"
  end

  test "la proposta finale compare con «Approva e avvia», che avvia il piano; la conversazione continua durante il piano" do
    FakePlanRunner.reply = "Ecco il piano.\n```tappa\n6\n```"
    FakePlanRunner.file = { "titolo" => "Farsi conoscere", "inizio" => "2026-12-14", "fine" => "2026-12-27",
                            "documento" => "## Strategia\nUna **rubrica** a settimana.", "scelte_divergenti" => "- Niente reel, per scelta.",
                            "obiettivi" => [ { "social" => "facebook", "misura" => "followers", "obiettivo" => 60, "motivo" => "Dieci in più" } ],
                            "calendario" => [ { "giorno" => "2026-12-15", "ora" => "18:30", "social" => [ "facebook" ], "formato" => "album",
                                                "rubrica" => "Dietro le quinte", "idea" => "Le foto della preparazione della festa" } ] }.to_json
    social_pages(:facebook).page_metrics.create!(measured_on: Date.new(2026, 12, 10), followers: 50)
    post organization_assistant_messages_path(@creola), params: { token: @token, plan_id: @plan.id, message: "Va bene, scrivilo" }
    assert_match(/Proposta di piano salvata/, @plan.assistant_conversation.messages.last.content)

    get organization_editorial_plan_path(@creola, @plan)
    assert_select ".proposta-piano h2", /Farsi conoscere/
    assert_select ".proposta-piano .tabella-obiettivi td", /Dieci in più/
    assert_select ".proposta-piano .documento-piano strong", "rubrica"
    assert_select ".proposta-piano .titolo-divergenze"
    assert_select "form[action=?] button", approve_organization_editorial_plan_path(@creola, @plan), text: "Approva e avvia"

    patch approve_organization_editorial_plan_path(@creola, @plan)
    assert_redirected_to organization_editorial_plan_path(@creola, @plan)
    assert @plan.reload.active?
    assert_equal 50, @plan.goals.first.baseline
    follow_redirect!
    assert_select ".avviso", /avviato/
    assert_select ".assistente[data-assistant-refresh-frame-value=?]", "piano-in-corso"
    assert_select ".assistente .msg-assistant", 1
    assert_select "turbo-frame#piano-in-corso .revisioni-piano"

    FakePlanRunner.file = nil
    FakePlanRunner.reply = "Ho capito, va bene così."
    post organization_assistant_messages_path(@creola), params: { token: @token, plan_id: @plan.id, message: "Ancora una cosa" }
    assert_response :success
    assert_equal "Ho capito, va bene così.", @plan.assistant_conversation.messages.last.content

    @plan.cancel!
    post organization_assistant_messages_path(@creola), params: { token: @token, plan_id: @plan.id, message: "E ora?" }
    assert_response :unprocessable_content
    assert_match(/Il piano è chiuso/, response.parsed_body["error"])
    get organization_editorial_plan_path(@creola, @plan)
    assert_select ".assistente", 0
    assert_select ".conversazione-piano summary", /4 messaggi/
  end

  test "non si approva un piano senza proposta o con l'inizio passato; l'ospite non scrive a Claude né approva" do
    patch approve_organization_editorial_plan_path(@creola, @plan)
    assert @plan.reload.preparing?
    follow_redirect!
    assert_select ".avviso", /Mancano le date/

    @plan.update!(starts_on: Date.new(2026, 12, 1), ends_on: Date.new(2026, 12, 20), document: "x")
    @plan.goals.create!(social_page: social_pages(:facebook), metric: "followers", target: 60)
    @plan.slots.create!(publish_at: Time.zone.parse("2026-12-05 18:00"), format: "foto", platforms: %w[facebook], idea: "x")
    patch approve_organization_editorial_plan_path(@creola, @plan)
    follow_redirect!
    assert_select ".avviso", /data di inizio è già passata/

    sign_out :user
    sign_in users(:ospite)
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "form[action=?]", approve_organization_editorial_plan_path(@creola, @plan), count: 0
    post organization_assistant_messages_path(@creola), params: { token: @token, plan_id: @plan.id, message: "Ciao" }
    assert_nil @plan.reload.assistant_conversation
  end
end
