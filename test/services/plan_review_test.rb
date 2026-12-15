require "test_helper"

# Fase 3 dei piani editoriali: le revisioni di Claude durante il piano e le modifiche che propone (PlanRevision),
# in attesa finché la persona non le applica.
class PlanReviewTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.parse("2026-12-08 10:00")
    @creola = organizations(:creola)
    @plan = @creola.editorial_plans.create!(title: "Farsi conoscere", status: "active", approved_at: Time.zone.parse("2026-11-30 9:00"),
                                            starts_on: Date.new(2026, 12, 1), ends_on: Date.new(2026, 12, 28),
                                            document: "## Strategia\nFoto il martedì.")
    @plan.goals.create!(social_page: social_pages(:facebook), metric: "followers", target: 60, baseline: 50)
    @published = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-02 18:00"), format: "foto", platforms: %w[facebook],
                                      idea: "Il presepe", post: posts(:mensa))
    @missed = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-05 18:00"), format: "storia", platforms: %w[facebook], idea: "Il sabato")
    @open = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-10 18:00"), format: "foto", platforms: %w[facebook], idea: "La festa")
    @later = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-15 18:00"), format: "album", platforms: %w[facebook],
                                 rubric: "Dietro le quinte", idea: "Le prove")
    @conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid, editorial_plan: @plan)
    PlanReviews.runner_class = FakePlanReviewRunner
    FakePlanReviewRunner.file = nil
    FakePlanReviewRunner.reply = "Va tutto bene."
    FakePlanReviewRunner.messages = []
    @refreshed = []
    refreshed = @refreshed
    @original_refresher = PlanReviews.stats_refresher
    PlanReviews.stats_refresher = ->(plan) { refreshed << plan.id }
  end

  teardown do
    PlanReviews.runner_class = PlanRunner
    PlanReviews.stats_refresher = @original_refresher
    FileUtils.rm_rf(@conversation.outbox)
  end

  def file = PlanConversation.file_data(@plan)

  def slot_entry(data, slot) = data["calendario"].find { |entry| entry["id"] == slot.id }

  test "durante il piano il file ha gli id delle caselle, il loro stato e quali sono bloccate" do
    data = file
    assert_equal [ @published, @missed, @open, @later ].map(&:id), data["calendario"].map { |entry| entry["id"] }
    assert_equal [ true, true, false, false ], data["calendario"].map { |entry| entry["bloccata"] }
    assert_equal "saltato", slot_entry(data, @missed)["stato"]
    assert PlanRevision.new(@plan, data).valid?
    assert PlanRevision.new(@plan, data).changes.none?, "il piano com'è: nessuna modifica"
  end

  test "modifiche valide: spostare, togliere e aggiungere caselle aperte e riscrivere la strategia; si applicano solo così" do
    data = file
    slot_entry(data, @open).merge!("giorno" => "2026-12-11", "ora" => "19:00", "idea" => "La festa, con le foto")
    data["calendario"].delete(slot_entry(data, @later))
    data["calendario"] << { "giorno" => "2026-12-20", "ora" => "10:00", "social" => [ "facebook", "instagram" ], "formato" => "video",
                            "rubrica" => "", "idea" => "Il video della festa" }
    data["documento"] = "## Strategia\nPiù video: rendono il doppio."

    revision = PlanRevision.new(@plan, data)
    assert revision.valid?, revision.errors.inspect
    changes = revision.changes
    assert_equal "1 casella nuova, 1 cambiata, 1 tolta, strategia riscritta", changes.summary
    assert_equal [ @open ], changes.changed.map(&:first)
    assert_equal %i[publish_at idea], changes.changed.first.last
    assert_equal [ @later ], changes.removed

    revision.apply!
    assert_equal Time.zone.parse("2026-12-11 19:00"), @open.reload.publish_at
    assert_not EditorialPlanSlot.exists?(@later.id)
    assert_equal "Il video della festa", @plan.slots.reload.last.idea
    assert_match "Più video", @plan.reload.document
    assert_equal "La festa, con le foto", @open.idea
    assert @published.reload.post, "la casella del post pubblicato resta com'era"
  end

  test "non cambiano titolo, date, obiettivi né le caselle bloccate" do
    data = file.merge("titolo" => "Un altro", "fine" => "2026-12-31")
    data["obiettivi"].first["obiettivo"] = 80
    slot_entry(data, @published)["idea"] = "Il presepe, rifatto"
    data["calendario"].delete(slot_entry(data, @missed))
    data["calendario"] << { "id" => 999_999, "giorno" => "2026-12-20", "ora" => "10:00", "social" => [ "facebook" ], "formato" => "foto", "idea" => "x" }
    data["calendario"] << { "giorno" => "2026-12-07", "ora" => "10:00", "social" => [ "facebook" ], "formato" => "foto", "idea" => "Nel passato" }

    errors = PlanRevision.new(@plan, data).check
    assert(errors.any? { |e| e.include?("Il titolo non cambia") })
    assert(errors.any? { |e| e.include?("Le date non cambiano") })
    assert(errors.any? { |e| e.include?("Gli obiettivi non cambiano") })
    assert(errors.any? { |e| e.include?("già collegata al post #{posts(:mensa).id}: non si cambia") })
    assert(errors.any? { |e| e.include?("Manca la casella id #{@missed.id}") && e.include?("ora è già passata") })
    assert(errors.any? { |e| e.include?("l'id 999999 non è una casella di questo piano") })
    assert(errors.any? { |e| e.include?("è già passato") })
  end

  test "alla fine di una risposta le modifiche restano in attesa; le stesse non si risalvano; il piano com'è le ritira" do
    outbox = @conversation.outbox.tap(&:mkpath)
    data = file
    slot_entry(data, @open)["ora"] = "20:00"
    outbox.join("piano.json").write(data.to_json)
    text = PlanConversation.after_reply(@plan, "Sposto la festa alle 20.", outbox)
    assert_match "✓ Modifiche al piano proposte (1 cambiata)", text
    assert_equal data, @plan.reload.pending_changes
    assert_equal Time.zone.parse("2026-12-10 18:00"), @open.reload.publish_at, "non applicate da sole"
    assert_equal data, PlanConversation.outbox_data(@plan), "Claude ritrova le modifiche in attesa"

    assert_equal "Già fatto.", PlanConversation.after_reply(@plan, "Già fatto.", outbox)

    outbox.join("piano.json").write(file.to_json)
    assert_match "ritirate", PlanConversation.after_reply(@plan, "Ci ho ripensato.", outbox)
    assert_nil @plan.reload.pending_changes

    outbox.join("piano.json").write(file.merge("titolo" => "Nuovo").to_json)
    assert_match "⚠ Le modifiche al piano non sono state salvate: Il titolo non cambia", PlanConversation.after_reply(@plan, "Ecco.", outbox)
  end

  test "applicare: si ricontrolla, perché nel frattempo una casella può essere stata collegata a un post" do
    data = file
    slot_entry(data, @open)["ora"] = "20:00"
    @plan.propose_changes!(data)
    @open.update!(post: posts(:festa_di_natale))
    error = assert_raises(ArgumentError) { @plan.apply_changes! }
    assert_match "non si possono più applicare", error.message

    @open.update!(post: nil)
    assert_equal "1 cambiata", @plan.apply_changes!.summary
    assert_nil @plan.reload.pending_changes
  end

  test "la revisione automatica: ogni 7 giorni dall'inizio, saltata se ne è appena stata chiesta una; mai nell'ultima settimana dopo la fine" do
    assert @plan.review_due?(Date.new(2026, 12, 8))
    assert_not @plan.review_due?(Date.new(2026, 12, 7))
    assert_equal Date.new(2026, 12, 8), @plan.next_review_on(Date.new(2026, 12, 7))
    assert_equal Date.new(2026, 12, 1)..Date.new(2026, 12, 7), @plan.review_period(Date.new(2026, 12, 8))

    travel_to Time.zone.parse("2026-12-07 15:00")
    @plan.reviews.create!(trigger: "manual", covered_from: Date.new(2026, 12, 1), covered_to: Date.new(2026, 12, 6), status: "done")
    assert_not @plan.review_due?(Date.new(2026, 12, 8)), "una chiesta il giorno prima basta"
    assert_equal Date.new(2026, 12, 7)..Date.new(2026, 12, 9), @plan.review_period(Date.new(2026, 12, 10)), "riparte da dove è rimasta"
    assert @plan.review_due?(Date.new(2026, 12, 16)), "il 15 non c'era e il computer era spento: parte il 16"
    assert_equal Date.new(2026, 12, 15), @plan.next_review_on(Date.new(2026, 12, 9))

    @plan.reviews.create!(trigger: "auto", covered_from: Date.new(2026, 12, 7), covered_to: Date.new(2026, 12, 14), status: "failed")
    assert @plan.review_due?(Date.new(2026, 12, 16)), "una non riuscita non conta"
    assert_nil @plan.next_review_on(Date.new(2026, 12, 29)), "dopo la fine niente revisioni: arriva il bilancio"
    assert_not @plan.reviewable?(Date.new(2026, 12, 1)), "il primo giorno non c'è ancora niente da guardare"
  end

  test "una revisione: messaggio dell'app nella chat, statistiche rilette, risposta di Claude, modifiche in attesa" do
    FakePlanReviewRunner.reply = "La festa rende poco alle 18: la sposto alle 20."
    FakePlanReviewRunner.file = lambda do |conversation|
      data = PlanConversation.outbox_data(conversation.editorial_plan) # il finto non è PlanRunner: niente file preparato
      data["calendario"].find { |entry| entry["id"] == @open.id }["ora"] = "20:00"
      data.to_json
    end
    review = PlanReviews.start!(@plan, trigger: "manual", user: users(:maestra))

    assert review.done?, review.error
    assert_equal Date.new(2026, 12, 1)..Date.new(2026, 12, 7), review.period
    assert_equal [ @plan.id ], @refreshed, "prima le statistiche di oggi"
    request, reply = @conversation.messages.last(2)
    assert_equal "user", request.role
    assert_match "↻ **Revisione del piano** (chiesta da #{users(:maestra).first_name}): guarda i giorni dal 1 dicembre al 7 dicembre", request.content
    assert_equal review.assistant_message, reply
    assert_match "la sposto alle 20", reply.content
    assert_match "✓ Modifiche al piano proposte", reply.content
    assert @plan.reload.pending_changes?
    assert_equal [ request.content ], FakePlanReviewRunner.messages
  end

  test "lo scheduler fa partire solo le revisioni arrivate al loro giorno, e una volta sola" do
    PlanReviews.start_due!(Date.new(2026, 12, 7))
    assert_empty @plan.reviews.reload

    PlanReviews.start_due!(Date.new(2026, 12, 8))
    assert_equal %w[auto], @plan.reviews.reload.map(&:trigger)
    assert_match "automatica, ogni 7 giorni", @conversation.messages.where(role: "user").last.content

    PlanReviews.start_due!(Date.new(2026, 12, 8))
    assert_equal 1, @plan.reviews.reload.size
  end

  test "lo stato del piano per Claude regge le misure intere (i follower) e un errore interno arriva alla revisione" do
    social_pages(:facebook).page_metrics.create!(measured_on: Date.new(2026, 12, 5), followers: 55)
    prompt = PlanRunner.new(@conversation).prompt("Ciao")
    assert_match "facebook followers: 50 → 60; finora 55 (50% della strada)", prompt

    FakePlanReviewRunner.file = ->(_conversation) { raise ArgumentError, "rotto" }
    review = PlanReviews.start!(@plan, trigger: "manual")
    assert review.failed?
    assert_equal "errore interno dell'app (ArgumentError: rotto)", review.error
  end

  test "il Claude del piano in corso riceve andamento, calendario con id e caselle bloccate, revisioni e modifiche in attesa" do
    @plan.reviews.create!(trigger: "auto", covered_from: Date.new(2026, 12, 1), covered_to: Date.new(2026, 12, 7), status: "done")
    @plan.propose_changes!(file)
    runner = PlanRunner.new(@conversation)
    prompt = runner.prompt("Ciao")
    assert_match "è IN CORSO dal 2026-12-01 al 2026-12-28 (28 giorni): oggi è il giorno 8 di 28", prompt
    assert_match "facebook followers: 50 → 60", prompt
    assert_match "- id #{@published.id} · 2026-12-02 18:00 · facebook · foto · Il presepe → in preparazione, post #{posts(:mensa).id} «La nostra mensa» [bloccata]", prompt
    assert_match(/id #{@missed.id} .* → saltato \[bloccata\]/, prompt)
    assert_match(/id #{@open.id} .* → da preparare$/, prompt)
    assert_match "Revisioni già fatte: 2026-12-08 (automatica, giorni 2026-12-01–2026-12-07)", prompt
    assert_match "modifiche che hai proposto", prompt

    system = runner.system_prompt
    assert_match "## Durante il piano: le revisioni", system
    assert_match "Ogni 7 giorni l'app ti chiede da sola una revisione", system
    assert_no_match(/Schola|Creola|Sancti/, system.split("## Che cosa puoi fare").first, "istruzioni generiche")
  end
end

# I pulsanti della pagina del piano in corso: revisione adesso, applica e scarta le modifiche.
class PlanReviewButtonsTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.parse("2026-12-08 10:00")
    @creola = organizations(:creola)
    @plan = @creola.editorial_plans.create!(title: "Farsi conoscere", status: "active", approved_at: Time.zone.parse("2026-11-30 9:00"),
                                            starts_on: Date.new(2026, 12, 1), ends_on: Date.new(2026, 12, 28), document: "Strategia.")
    @plan.goals.create!(social_page: social_pages(:facebook), metric: "followers", target: 60, baseline: 50)
    @slot = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-10 18:00"), format: "foto", platforms: %w[facebook], idea: "La festa")
    PlanReviews.runner_class = FakePlanReviewRunner
    FakePlanReviewRunner.file = nil
    @original_refresher = PlanReviews.stats_refresher
    PlanReviews.stats_refresher = ->(_plan) {}
  end

  teardown do
    PlanReviews.runner_class = PlanRunner
    PlanReviews.stats_refresher = @original_refresher
    AssistantConversation.find_each { |c| FileUtils.rm_rf(c.outbox) }
  end

  def changed_file
    data = PlanConversation.file_data(@plan)
    data["calendario"].first["ora"] = "20:00"
    data
  end

  test "«Chiedi una revisione adesso» fa partire Claude nella chat; le modifiche si vedono come differenze e si applicano" do
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "form[action=?] button", review_organization_editorial_plan_path(@creola, @plan), text: "Chiedi una revisione adesso"
    assert_select ".revisioni-piano .aiuto", /Ancora nessuna revisione/

    post review_organization_editorial_plan_path(@creola, @plan)
    assert_redirected_to organization_editorial_plan_path(@creola, @plan)
    assert_equal %w[manual], @plan.reviews.reload.map(&:trigger)
    follow_redirect!
    assert_select ".elenco-revisioni li", /chiesta · giorni dal 1 dic al 7 dic/
    assert_select ".assistente .msg-assistant", 1

    @plan.propose_changes!(changed_file)
    get organization_editorial_plan_path(@creola, @plan), headers: { "Turbo-Frame" => "piano-in-corso" }
    assert_select "turbo-frame#piano-in-corso .modifica-cambiata .campi-modificati li", /giorno e ora/
    assert_select ".modifiche-piano button", "Applica le modifiche"

    patch apply_changes_organization_editorial_plan_path(@creola, @plan)
    follow_redirect!
    assert_select ".avviso", /Modifiche applicate: 1 cambiata/
    assert_equal 20, @slot.reload.publish_at.hour
    assert_select ".modifiche-piano", 0
  end

  test "scartare lascia il piano com'è; l'ospite non vede i pulsanti e non può usarli" do
    @plan.propose_changes!(changed_file)
    delete discard_changes_organization_editorial_plan_path(@creola, @plan)
    assert_nil @plan.reload.pending_changes
    assert_equal 18, @slot.reload.publish_at.hour

    @plan.propose_changes!(changed_file)
    sign_in users(:ospite)
    get organization_editorial_plan_path(@creola, @plan)
    assert_select ".modifiche-piano"
    assert_select ".modifiche-piano button", 0
    assert_select ".assistente", 0
    patch apply_changes_organization_editorial_plan_path(@creola, @plan)
    assert @plan.reload.pending_changes?
    post review_organization_editorial_plan_path(@creola, @plan)
    assert_empty @plan.reviews.reload
  end
end
