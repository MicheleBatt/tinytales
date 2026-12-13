require "test_helper"

# La preparazione di un piano editoriale: la proposta di Claude (piano.json), la tappa, il Claude del piano
# e le sue istruzioni, senza preferenze già pronte.
class PlanPreparationTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.parse("2026-12-11 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
    @page.page_metrics.create!(measured_on: Date.new(2026, 12, 9), followers: 50, views: 30, reach: 12, engagements: 3)
    @plan = @creola.editorial_plans.create!(title: "In preparazione")
    @conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid, editorial_plan: @plan)
  end

  teardown { FileUtils.rm_rf(@conversation.outbox) }

  def data(**changes)
    { "titolo" => "Farsi conoscere", "inizio" => "2026-12-14", "fine" => "2027-01-10",
      "documento" => "## Punto di partenza\nTesto.", "scelte_divergenti" => "",
      "obiettivi" => [ { "social" => "facebook", "misura" => "followers", "obiettivo" => 70, "motivo" => "Venti in più" },
                       { "social" => "facebook", "misura" => "content_reach", "obiettivo" => "45,5", "motivo" => "" } ],
      "calendario" => [ { "giorno" => "2026-12-15", "ora" => "18:30", "social" => [ "facebook" ], "formato" => "album",
                          "rubrica" => "Dietro le quinte", "idea" => "Le foto della preparazione" },
                        { "giorno" => "2026-12-17", "ora" => "8.15", "social" => "facebook", "formato" => "storia", "rubrica" => "",
                          "idea" => "Il buongiorno del giovedì" } ] }.merge(changes)
  end

  test "una proposta valida si salva sul piano in preparazione, al posto della precedente" do
    proposal = PlanProposal.new(@plan, data)
    assert proposal.valid?, proposal.errors.inspect
    proposal.apply!
    @plan.reload
    assert_equal "Farsi conoscere", @plan.title
    assert_equal 28, @plan.duration_days, "la durata la decide la proposta"
    assert_nil @plan.deviations
    assert_equal [ [ "followers", 70 ], [ "content_reach", 45.5 ] ], @plan.goals.map { |g| [ g.metric, g.target.to_f ] }
    assert @plan.proposal?

    PlanProposal.new(@plan, data("obiettivi" => [ { "social" => "facebook", "misura" => "page_views", "obiettivo" => 40 } ])).apply!
    assert_equal %w[page_views], @plan.reload.goals.map(&:metric)
  end

  test "una proposta sbagliata dice che cosa correggere, e non si salva" do
    errors = PlanProposal.new(@plan, data("inizio" => "2026-12-01", "fine" => "2026-11-30", "documento" => "",
                                          "obiettivi" => [ { "social" => "tiktok", "misura" => "followers", "obiettivo" => 1 },
                                                           { "social" => "facebook", "misura" => "like", "obiettivo" => 1 },
                                                           { "social" => "facebook", "misura" => "page_visits", "obiettivo" => 1 },
                                                           { "social" => "facebook", "misura" => "followers", "obiettivo" => -3 } ])).check
    assert_includes errors, "Manca il documento del piano."
    assert(errors.any? { |e| e.include?("è già passata") })
    assert_includes errors, "La fine viene prima dell'inizio."
    assert(errors.any? { |e| e.include?("social «tiktok» sconosciuto") })
    assert(errors.any? { |e| e.include?("misura «like» sconosciuta") })
    assert(errors.any? { |e| e.include?("page_visits non è misurabile su Facebook") }, "Facebook non ha mai dato le visite in questa prova")
    assert(errors.any? { |e| e.include?("numero non negativo") })
    assert_raises(ArgumentError) { PlanProposal.new(@plan, data("obiettivi" => [])).apply! }
    assert_not PlanProposal.new(@plan, [ 1, 2 ]).valid?
  end

  test "alla fine di una risposta: la tappa si salva e il suo blocco sparisce; la proposta nuova si salva con una riga di esito" do
    reply = "Ecco la diagnosi.\n\n```tappa\n2\n```\n"
    assert_equal "Ecco la diagnosi.", PlanConversation.after_reply(@plan, reply, @conversation.outbox)
    assert_equal 2, @plan.reload.stage

    @conversation.outbox.join("piano.json").write(data.to_json)
    text = PlanConversation.after_reply(@plan, "La proposta è pronta.\n```tappa\n6\n```", @conversation.outbox)
    assert_match(/Proposta di piano salvata/, text)
    assert_equal 6, @plan.reload.stage
    assert @plan.proposal?

    @conversation.outbox.join("piano.json").write(JSON.pretty_generate(PlanConversation.file_data(@plan)))
    assert_equal "Nulla di nuovo.", PlanConversation.after_reply(@plan, "Nulla di nuovo.", @conversation.outbox), "la stessa proposta: nessuna riga"

    @conversation.outbox.join("piano.json").write("{ rotto")
    assert_match(/non è stata salvata: Il file non è un JSON valido/, PlanConversation.after_reply(@plan, "Rifatto.", @conversation.outbox))
    assert_equal "Farsi conoscere", @plan.reload.title, "resta l'ultima proposta valida"
  end

  test "il Claude del piano: istruzioni proprie con le misure, stato del piano e misure utilizzabili a ogni messaggio" do
    PlanProposal.new(@plan, data).apply!
    @plan.update!(stage: 6)
    runner = PlanRunner.new(@conversation)
    system = runner.system_prompt
    assert_includes system, "Prepari il piano editoriale di «#{@creola.name}»"
    assert_includes system, "`content_shares`: Condivisioni, media per contenuto pubblicato"
    assert_includes system, @creola.assistant_instructions.to_s.lines.first.strip, "le istruzioni specifiche dell'organizzazione"
    assert_not_includes system, "%{"

    prompt = runner.prompt("Va bene così?")
    assert_includes prompt, "Tappa attuale: 6 (Proposta finale)"
    assert_includes prompt, "«Farsi conoscere», dal 2026-12-14 al 2027-01-10"
    assert_includes prompt, "facebook: followers → 70"
    assert_match(/- facebook .*followers, .*non misurabili: page_visits/, prompt)
    assert_includes prompt, "[Piani precedenti di «#{@creola.name}»]\nNessuno."
    assert_includes prompt, "[Messaggio]\nVa bene così?"
    assert_not runner.command.any? { |arg| arg.to_s.end_with?("/memory") }, "nessuna memoria"
  end

  test "le istruzioni del piano sono generiche: nessuna organizzazione, nessun giorno, nessuna durata o formato preferiti" do
    text = PlanRunner::INSTRUCTIONS.read
    %w[Creola Schola Goretti Michaeli lunedì martedì mercoledì giovedì venerdì sabato domenica].each do |word|
      assert_no_match(/#{word}/i, text, "«#{word}» non deve comparire nelle istruzioni del piano")
    end
    assert_no_match(/\b\d+\s*(giorni|settimane|mesi)\b/i, text, "nessuna durata suggerita")
    assert_includes text, "Nessuna durata è giusta a priori"
    assert_includes text, "Nessun giorno è fisso"
    assert_includes text, "severo e diretto"
  end

  test "con un piano in corso, chat dei post e proposte ricevono la sua strategia" do
    conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid, post: posts(:mensa))
    assert_not_includes AssistantRunner.new(conversation).system_prompt, "Piano editoriale in corso"

    PlanProposal.new(@plan, data("documento" => "## Strategia\nRaccontare il quartiere.")).apply!
    @plan.approve!
    travel_to Time.zone.parse("2026-12-16 10:00")
    prompt = AssistantRunner.new(conversation).system_prompt
    assert_includes prompt, "### Piano editoriale in corso: «Farsi conoscere» (dal 2026-12-14 al 2027-01-10, giorno 3 di 28)"
    assert_includes prompt, "#### Strategia\nRaccontare il quartiere."
  ensure
    FileUtils.rm_rf(conversation.outbox) if conversation
  end

  test "le conversazioni dei piani non si cancellano con la pulizia delle chat senza post" do
    @conversation.update_column(:updated_at, 2.months.ago)
    AssistantConversation.cleanup_orphans!
    assert AssistantConversation.exists?(@conversation.id)
  end
end
