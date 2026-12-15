require "test_helper"

# Fase 4 dei piani editoriali: il bilancio finale di Claude alla chiusura del piano, il suo PDF e la memoria per il
# piano successivo. Dati finti.
class PlanFinalReportTest < ActiveSupport::TestCase
  REPORT = <<~MD
    ## Com'è andata
    Follower da 50 a 58: obiettivo di 60 non raggiunto.

    ## Che cosa ha funzionato
    I video del sabato: il doppio delle visualizzazioni medie.

    ## Che cosa non ha funzionato
    Le foto della sera.

    ## Lezioni per il prossimo piano
    - Più video il sabato mattina (3 su 3, dato solido).
  MD

  setup do
    travel_to Time.zone.parse("2026-12-30 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
    @plan = @creola.editorial_plans.create!(title: "Farsi conoscere", status: "active", approved_at: Time.zone.parse("2026-11-30 9:00"),
                                            starts_on: Date.new(2026, 12, 1), ends_on: Date.new(2026, 12, 27), document: "## Strategia\nVideo.")
    @goal = @plan.goals.create!(social_page: @page, metric: "followers", target: 60, baseline: 50)
    @slot = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-05 10:00"), format: "video", platforms: %w[facebook],
                                idea: "Il video del sabato", post: posts(:mensa))
    @plan.slots.create!(publish_at: Time.zone.parse("2026-12-09 20:00"), format: "foto", platforms: %w[facebook], idea: "La foto della sera")
    publication = Publication.find_or_create_by!(post: posts(:mensa), social_page: @page)
    publication.update!(remote_id: "fb_1")
    PublicationMetric.record!(publication, views: 240, reach: 180, reactions: 21, shares: 3, at: Time.zone.parse("2026-12-20 12:00"))
    (Date.new(2026, 11, 20)..Date.new(2026, 12, 27)).each_with_index do |day, i|
      @page.page_metrics.create!(measured_on: day, followers: 48 + (i / 4), views: 100 + i)
    end
    @conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid, editorial_plan: @plan)

    PlanReviews.runner_class = FakePlanReviewRunner
    FakePlanReviewRunner.reply = "Ecco il bilancio, in breve: un obiettivo mancato di poco."
    FakePlanReviewRunner.messages = []
    FakePlanReviewRunner.file = nil
    @original_refresher = PlanReviews.stats_refresher
    PlanReviews.stats_refresher = ->(_plan) {}
  end

  teardown do
    PlanReviews.runner_class = PlanRunner
    PlanReviews.stats_refresher = @original_refresher
    FakePlanReviewRunner.file = nil
    PlanReport.printer = nil
    FileUtils.rm_rf(@conversation.outbox)
  end

  test "il controllo del bilancio: le quattro sezioni, le lezioni non vuote, la lunghezza" do
    assert_empty PlanFinalReport.check(REPORT)
    assert_equal [ "Il bilancio è vuoto." ], PlanFinalReport.check("  ")
    errors = PlanFinalReport.check("## Com’è andata\nBene.\n## Lezioni per il prossimo piano\n")
    assert_match "Mancano le sezioni: «## Che cosa ha funzionato», «## Che cosa non ha funzionato»", errors.join
    assert_match "La sezione «Lezioni per il prossimo piano» è vuota", errors.join
    assert_match "troppo lungo", PlanFinalReport.check(REPORT + "x" * 12_000).join
    assert_match "Niente tabelle", PlanFinalReport.check(REPORT + "\n| Obiettivo | Risultato |\n| --- | --- |\n").join
    assert_equal "- Più video il sabato mattina (3 su 3, dato solido).", PlanFinalReport.lessons(REPORT)
  end

  test "lo scheduler chiude il piano finito e fa scrivere il bilancio una volta sola; il bilancio si salva sul piano" do
    report = REPORT
    FakePlanReviewRunner.reply = "Riassunto del bilancio."
    outbox = @conversation.outbox
    original_run = FakePlanReviewRunner.instance_method(:run)
    FakePlanReviewRunner.define_method(:run) do |message, attachments: [], &block|
      outbox.mkpath
      outbox.join("bilancio.md").write(report)
      original_run.bind_call(self, message, attachments:, &block)
    end

    PlanReviews.start_due!(Date.new(2026, 12, 28))
    assert @plan.reload.active?, "il giorno dopo la fine aspetta i numeri dell'ultimo giorno"

    PlanReviews.start_due!(Date.new(2026, 12, 29))
    assert @plan.reload.completed?
    review = @plan.reviews.last
    assert review.final? && review.done?, review.error
    assert_equal @plan.period, review.period
    assert_match "📊 **Bilancio finale del piano**", FakePlanReviewRunner.messages.last
    assert_equal REPORT.strip, @plan.final_report
    assert_match "✓ Bilancio salvato", review.assistant_message.content
    assert_equal 57, @goal.reload.final.to_i, "risultato rimisurato: follower all'ultimo giorno"

    PlanReviews.start_due!(Date.new(2026, 12, 30))
    assert_equal 1, @plan.reviews.where(trigger: "final").count
  ensure
    FakePlanReviewRunner.define_method(:run, original_run) if original_run
  end

  test "alla fine della risposta: senza file o con un bilancio incompleto non si salva, e lo si dice" do
    @plan.close!
    outbox = @conversation.outbox.tap(&:mkpath)
    assert_match "⚠ Il bilancio non è stato salvato: manca il file bilancio.md", PlanConversation.after_reply(@plan, "Fatto.", outbox)
    outbox.join("bilancio.md").write("## Com'è andata\nBene.")
    assert_match "⚠ Il bilancio non è stato salvato: Mancano le sezioni", PlanConversation.after_reply(@plan, "Fatto.", outbox)
    assert_nil @plan.reload.final_report
    outbox.join("bilancio.md").write(REPORT)
    assert_match "✓ Bilancio salvato", PlanConversation.after_reply(@plan, "Fatto.", outbox)
    assert_equal "Già fatto.", PlanConversation.after_reply(@plan, "Già fatto.", outbox), "lo stesso bilancio non si risalva"
  end

  test "il Claude del bilancio riceve risultati e numeri dei contenuti; quello del piano successivo, la memoria" do
    @plan.close!
    prompt = PlanRunner.new(@conversation).prompt("Bilancio")
    assert_match "è CONCLUSO: era dal 2026-12-01 al 2026-12-27 (27 giorni)", prompt
    assert_match "facebook followers: 50 → 60; risultato 57 — non raggiunto", prompt
    assert_match "Il video del sabato → in preparazione, post #{posts(:mensa).id} «La nostra mensa» [facebook: 240 visualizzazioni, 180 persone, 21 reazioni, 3 condivisioni]", prompt
    assert_match "Il bilancio va scritto in", prompt
    assert_match "La strategia del piano (il documento approvato, con le modifiche applicate durante il piano):\n## Strategia\nVideo.", prompt
    assert_match "Le scelte che si sono discostate dalla tua raccomandazione:\nnessuna.", prompt

    @plan.save_final_report!(REPORT)
    older = @creola.editorial_plans.create!(title: "Il primo", status: "completed", starts_on: Date.new(2026, 9, 1), ends_on: Date.new(2026, 9, 30),
                                            closed_at: Time.zone.parse("2026-10-02"), final_report: REPORT.sub("Più video", "Più foto"))
    middle = @creola.editorial_plans.create!(title: "Il secondo", status: "completed", starts_on: Date.new(2026, 10, 1), ends_on: Date.new(2026, 10, 30),
                                             closed_at: Time.zone.parse("2026-11-02"), final_report: REPORT)
    assert older && middle
    next_plan = @creola.editorial_plans.create!(title: "Nuovo")
    next_conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid, editorial_plan: next_plan)
    memory = PlanRunner.new(next_conversation).prompt("Iniziamo")[/\[Piani precedenti.*?(?=\[Messaggio\])/m]
    assert_equal 2, memory.scan("il bilancio di Claude:").size, "il bilancio intero dei due più recenti"
    assert_match "«Il primo»", memory
    assert_match "le lezioni del bilancio:\n    - Più foto il sabato mattina", memory
    assert_no_match "## Che cosa ha funzionato", memory.split("«Il primo»").last, "del più vecchio solo le lezioni"
  ensure
    FileUtils.rm_rf(next_conversation.outbox) if next_conversation
  end

  test "il PDF del bilancio: risultati, grafici prima e durante, bilancio, calendario con i numeri, strategia" do
    @plan.close!
    @plan.save_final_report!(REPORT)
    html = PlanReport.new(@plan).html
    assert_match "BILANCIO DEL PIANO EDITORIALE", html
    assert_match "0 su 1", html, "obiettivi raggiunti"
    assert_match "Non raggiunto", html
    assert_match "+14 %", html, "variazione dei follower rispetto alla partenza"
    assert_match "prima del piano (periodo di confronto)", html
    assert_equal 2, html.scan("<svg").size, "follower e visualizzazioni della pagina"
    assert_match "Lezioni per il prossimo piano", html
    assert_match "La nostra mensa", html
    assert_match "<td>240</td>", html
    assert_match "Appendice: la strategia del piano", html

    printed = []
    PlanReport.printer = ->(html_path, pdf_path) { printed << File.read(html_path); File.write(pdf_path, "%PDF-finto") }
    assert_equal "%PDF-finto", PlanReport.new(@plan).to_pdf
    assert_equal 1, printed.size
    assert_equal "bilancio-farsi-conoscere-2026-12-01-2026-12-27.pdf", PlanReport.new(@plan).filename
  end
end

# La pagina di un piano concluso: il bilancio, il suo PDF e «Scrivi / Rifai il bilancio».
class PlanFinalReportPageTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.parse("2026-12-30 10:00")
    @creola = organizations(:creola)
    @plan = @creola.editorial_plans.create!(title: "Farsi conoscere", status: "completed", approved_at: Time.zone.parse("2026-11-30 9:00"),
                                            starts_on: Date.new(2026, 12, 1), ends_on: Date.new(2026, 12, 27), closed_at: Time.zone.parse("2026-12-29"),
                                            document: "Strategia.")
    @plan.goals.create!(social_page: social_pages(:facebook), metric: "followers", target: 60, baseline: 50, final: 61)
    PlanReviews.runner_class = FakePlanReviewRunner
    FakePlanReviewRunner.file = nil
    FakePlanReviewRunner.reply = "Senza file."
    @original_refresher = PlanReviews.stats_refresher
    PlanReviews.stats_refresher = ->(_plan) {}
    PlanReport.printer = ->(_html, pdf_path) { File.write(pdf_path, "%PDF-finto") }
  end

  teardown do
    PlanReviews.runner_class = PlanRunner
    PlanReviews.stats_refresher = @original_refresher
    PlanReport.printer = nil
    AssistantConversation.find_each { |c| FileUtils.rm_rf(c.outbox) }
  end

  test "senza bilancio: «Scrivi il bilancio» fa partire Claude; se non salva il file, si vede e si può richiedere" do
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#bilancio .aiuto", /lo scrive da solo/
    assert_select "#bilancio form[action=?] button", final_report_organization_editorial_plan_path(@creola, @plan), text: "Scrivi il bilancio"

    post final_report_organization_editorial_plan_path(@creola, @plan)
    assert_redirected_to organization_editorial_plan_path(@creola, @plan, anchor: "bilancio")
    follow_redirect!
    assert_select "#bilancio .aiuto", /senza salvare il bilancio/
    assert_match "⚠ Il bilancio non è stato salvato", @plan.assistant_conversation.messages.last.content
    assert_select ".conversazione-piano summary", /La conversazione con Claude \(2 messaggi\)/
  end

  test "con il bilancio: il testo, il PDF da scaricare (anche per l'ospite) e «Rifai il bilancio» solo per chi modifica" do
    @plan.save_final_report!(PlanFinalReportTest::REPORT)
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#bilancio .testo-markdown h4", "Lezioni per il prossimo piano"
    assert_select "#bilancio button", "Rifai il bilancio"

    get final_report_pdf_organization_editorial_plan_path(@creola, @plan)
    assert_equal "application/pdf", response.media_type
    assert_equal "%PDF-finto", response.body

    sign_in users(:ospite)
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#bilancio a", /Scarica il bilancio in PDF/
    assert_select "#bilancio button", 0
    get final_report_pdf_organization_editorial_plan_path(@creola, @plan)
    assert_equal "%PDF-finto", response.body
    post final_report_organization_editorial_plan_path(@creola, @plan)
    assert_empty @plan.reviews.reload
  end
end
