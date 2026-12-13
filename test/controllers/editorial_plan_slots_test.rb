require "test_helper"

# Il calendario a caselle di un piano: la proposta di Claude, la vista, il collegamento ai post (da «Prepara»,
# da «Collega un post» e dalle proposte di Claude) e quello che ne sa il Claude dei post.
class EditorialPlanSlotsTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.parse("2026-12-11 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
    @page.page_metrics.create!(measured_on: Date.new(2026, 12, 10), followers: 50)
    @plan = @creola.editorial_plans.create!(title: "Farsi conoscere", starts_on: Date.new(2026, 12, 14), ends_on: Date.new(2026, 12, 27),
                                            document: "## Strategia\nRaccontare la scuola.")
    @plan.goals.create!(social_page: @page, metric: "followers", target: 60)
    @album = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-15 18:30"), format: "album", platforms: %w[facebook],
                                 rubric: "Dietro le quinte", idea: "Le foto della preparazione della festa")
    @story = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-17 08:15"), format: "storia", platforms: %w[facebook], idea: "Il buongiorno")
  end

  teardown { AssistantConversation.find_each { |c| FileUtils.rm_rf(c.outbox) } }

  test "la proposta di Claude controlla le caselle e le salva al posto delle precedenti" do
    @plan.update!(starts_on: nil, ends_on: nil)
    data = { "titolo" => "T", "inizio" => "2026-12-14", "fine" => "2026-12-20", "documento" => "D",
             "obiettivi" => [ { "social" => "facebook", "misura" => "followers", "obiettivo" => 60 } ] }
    errors = PlanProposal.new(@plan, data.merge("calendario" => [
      { "giorno" => "2026-12-30", "ora" => "18:00", "social" => [ "facebook" ], "formato" => "foto", "idea" => "Fuori" },
      { "giorno" => "2026-12-14", "ora" => "25:00", "social" => [ "tiktok" ], "formato" => "reel", "idea" => "" },
      { "giorno" => "2026-12-15", "ora" => "18:00", "social" => [ "instagram" ], "formato" => "testo", "idea" => "Solo testo" }
    ])).check
    assert(errors.any? { |e| e.start_with?("Casella 1: il 2026-12-30 è fuori dal periodo") })
    assert_includes errors, "Casella 2: ora mancante o non valida (HH:MM)."
    assert(errors.any? { |e| e.start_with?("Casella 2: social sconosciuti (tiktok)") })
    assert(errors.any? { |e| e.start_with?("Casella 2: formato «reel» sconosciuto") })
    assert_includes errors, "Casella 2: manca l'idea."
    assert_includes errors, "Casella 3: Instagram non pubblica post di solo testo."
    assert_includes PlanProposal.new(@plan, data).check, "Manca il calendario: serve almeno una casella."

    proposal = PlanProposal.new(@plan, data.merge("calendario" => [
      { "giorno" => "2026-12-16", "ora" => "9.05", "social" => "Facebook", "formato" => "video", "rubrica" => " ", "idea" => "Il coro" } ]))
    assert proposal.valid?, proposal.errors.inspect
    proposal.apply!
    slot = @plan.reload.slots.sole
    assert_equal [ Time.zone.parse("2026-12-16 09:05"), %w[facebook], "video", nil, "Il coro" ],
                 [ slot.publish_at, slot.platforms, slot.format, slot.rubric, slot.idea ]
    assert_match(/1 caselle nel calendario/, proposal.summary)
    assert_equal [ { "giorno" => "2026-12-16", "ora" => "09:05", "social" => [ "facebook" ], "formato" => "video", "rubrica" => "", "idea" => "Il coro" } ],
                 PlanConversation.file_data(@plan)["calendario"], "la proposta salvata torna nel file così com'è"
  end

  test "il calendario sta nella proposta e, nel piano in corso, ogni casella ha stato e azioni" do
    get organization_editorial_plan_path(@creola, @plan)
    assert_select ".proposta-piano .settimana-piano", 2
    assert_select ".proposta-piano #casella-#{@album.id} .casella-rubrica", "Dietro le quinte"
    assert_select ".proposta-piano .casella-stato", 0, "nella proposta niente stati"

    @plan.approve!
    @creola.posts.create!(title: "Già pronto", user: users(:michele), status: "draft")
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#casella-#{@album.id}.casella-todo .casella-stato", "Da preparare"
    assert_select "#casella-#{@album.id} a[href=?]", new_organization_post_path(@creola, casella: @album.id), text: "Prepara"
    assert_select "#casella-#{@album.id} .casella-collega option", text: /Già pronto/
    assert_select "#casella-#{@story.id} .casella-collega option", { text: /Già pronto/, count: 0 }, "a una storia solo storie"
    assert_select ".calendario-conteggi", /2 caselle/

    travel_to Time.zone.parse("2026-12-16 10:00")
    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#casella-#{@album.id} .casella-stato", "Saltato"
  end

  test "«Prepara» apre il form già compilato dalla casella, e il post nuovo si collega" do
    @plan.approve!
    get new_organization_post_path(@creola, casella: @story.id)
    assert_select "form.modulo[data-post-kind=story][data-plan-slot=?]", @story.id.to_s
    assert_select "input[name=plan_slot_id][value=?]", @story.id.to_s
    assert_select "input[name='post[title]'][value=?]", "Il buongiorno"
    assert_select ".avviso-casella", /piano/
    assert_select ".spunto", /casella del piano/

    get new_organization_post_path(@creola, casella: @album.id)
    assert_select "input[name='post[title]'][value=?]", "Dietro le quinte: Le foto della preparazione della festa"
    assert_select "textarea[name='post[notes]']", /Dal piano editoriale «Farsi conoscere», rubrica «Dietro le quinte»/
    post organization_posts_path(@creola), params: { plan_slot_id: @album.id, post: { kind: "post", title: "Festa", body: "Ciao",
                                                                                     social_page_ids: [ @page.id ] } }
    created = Post.order(:id).last
    assert_equal created, @album.reload.post
    follow_redirect!
    assert_select ".avviso-casella a[href*=?]", "casella-#{@album.id}"

    get organization_editorial_plan_path(@creola, @plan)
    assert_select "#casella-#{@album.id}.casella-draft a", "Festa"
  end

  test "si collega un post esistente e si scollega; mai un post già collegato, di un altro tipo o di un ospite" do
    @plan.approve!
    draft = @creola.posts.create!(title: "Bozza", user: users(:michele), status: "draft")
    patch link_organization_editorial_plan_slot_path(@creola, @plan, @story), params: { post_id: draft.id }
    assert_nil @story.reload.post, "una storia non si realizza con un post"

    patch link_organization_editorial_plan_slot_path(@creola, @plan, @album), params: { post_id: draft.id }
    assert_redirected_to organization_editorial_plan_path(@creola, @plan, anchor: "casella-#{@album.id}")
    assert_equal draft, @album.reload.post

    other = @plan.slots.create!(publish_at: Time.zone.parse("2026-12-20 10:00"), format: "foto", platforms: %w[facebook], idea: "Altro")
    patch link_organization_editorial_plan_slot_path(@creola, @plan, other), params: { post_id: draft.id }
    assert_nil other.reload.post, "un post realizza una casella sola"

    patch unlink_organization_editorial_plan_slot_path(@creola, @plan, @album)
    assert_nil @album.reload.post
    assert Post.exists?(draft.id)

    sign_out :user
    sign_in users(:ospite)
    patch link_organization_editorial_plan_slot_path(@creola, @plan, @album), params: { post_id: draft.id }
    assert_nil @album.reload.post
  end

  test "il Claude dei post conosce il calendario del piano e la casella che sta preparando" do
    @plan.approve!
    conversation = @creola.assistant_conversations.create!(token: SecureRandom.uuid)
    runner = AssistantRunner.new(conversation, form_state: { kind: "story", plan_slot: @story.id.to_s })
    assert_includes runner.system_prompt, "- casella #{@album.id}: 2026-12-15 18:30 · facebook · album · rubrica «Dietro le quinte» · " \
                                          "Le foto della preparazione della festa → da preparare"
    assert_includes runner.prompt("Vai"), "casella #{@story.id}: 2026-12-17 08:15 · facebook · storia · Il buongiorno"

    other = organizations(:san_michele).assistant_conversations.create!(token: SecureRandom.uuid)
    assert_not_includes AssistantRunner.new(other, form_state: { plan_slot: @story.id.to_s }).prompt("Vai"), "Casella del piano",
                        "mai la casella di un'altra organizzazione"
  end

  test "una proposta di Claude può realizzare una casella: la bozza nasce sui suoi social e si collega" do
    @plan.approve!
    batch = PostSuggestionBatch.new(SecureRandom.uuid, @creola)
    error = assert_raises(PostSuggestionBatch::InvalidProposal) { batch.add({ "titolo" => "X", "data" => "2026-12-15T18:30", "casella" => @story.id }) }
    assert_match(/è una storia/, error.message)
    proposal = batch.add({ "titolo" => "Festa", "data" => "2026-12-15T18:30", "testo" => "Ciao", "casella" => @album.id })
    batch.approve_one!(proposal["id"], user: users(:michele))
    assert_equal "Festa", @album.reload.post.title
    assert_equal [ @page ], @album.post.social_pages.to_a
    assert_raises(PostSuggestionBatch::InvalidProposal) { batch.add({ "titolo" => "Y", "data" => "2026-12-15T18:30", "casella" => @album.id }) }
  ensure
    batch&.discard!
  end
end
