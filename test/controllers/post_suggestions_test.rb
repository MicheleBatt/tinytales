require "test_helper"

class PostSuggestionsTest < ActionDispatch::IntegrationTest
  # Al posto di Claude Code: lavora un po', salva tre proposte come file (una fuori periodo),
  # più un file rovinato, e chiude. L'ultima proposta arriva solo alla fine, senza altri eventi dopo.
  class FakeRunner
    cattr_accessor :proposals

    def initialize(batch)
      @batch = batch
    end

    def run(_message = nil, attachments: [])
      yield({ type: "activity", text: "Leggo orari_calendario.html" })
      yield({ type: "delta", text: "Guardo il calendario.\n" })
      *first, last = proposals
      first.each_with_index do |proposal, index|
        @batch.outbox.join(format("proposta-%02d.json", index + 1)).write(JSON.generate(proposal))
        yield({ type: "activity", text: "Scrivo proposta-0#{index + 1}.json" })
      end
      @batch.outbox.join("proposta-09.json").write("{ non è json")
      "Ho proposto due post\nper coprire dicembre.".chars.each_slice(5) { |piece| yield({ type: "delta", text: piece.join }) }
      @batch.outbox.join("proposta-10.json").write(JSON.generate(last))
      yield({ type: "done", error: nil })
    end

    def stop; end
  end

  setup do
    @original_runner = PostSuggestionsController.runner_class
    PostSuggestionsController.runner_class = FakeRunner
    @token = SecureRandom.uuid
    @batch = PostSuggestionBatch.new(@token, organizations(:creola))
    graphic = @batch.outbox.join("auguri.png")
    FileUtils.cp(file_fixture("sample.jpg"), graphic)
    FakeRunner.proposals = [
      { "titolo" => "Auguri di Natale", "data" => "2026-12-22T20:30", "testo" => "Buon Natale!\nDa tutti noi.",
        "note" => "", "file" => [ graphic.to_s ], "motivo" => "Dicembre è scoperto." },
      { "titolo" => "Troppo lontano", "data" => "2027-06-01T20:30", "testo" => "", "note" => "", "file" => [] },
      { "titolo" => "Lavoretti", "data" => "2026-12-03T20:30", "testo" => "",
        "note" => "Manca la foto dei lavoretti.", "file" => [ "/etc/passwd" ], "motivo" => "" }
    ]
  end

  teardown do
    PostSuggestionsController.runner_class = @original_runner
    @batch.discard!
  end

  # L'avvio risponde con l'indirizzo degli eventi; gli eventi si leggono da lì (nei test il lavoro è già finito).
  def events
    body = response.parsed_body
    if body["events"].is_a?(String)
      get body["events"], params: { da: 0 }
      body = response.parsed_body
    end
    body["events"]
  end

  test "l'elenco ha il bottone e la finestra con la spiegazione" do
    get organization_posts_path(organizations(:creola))
    assert_select ".azioni-testa button.bottone-claude[data-action='post-suggestions#open']", /Proponi post con Claude/
    assert_select "dialog.proposte .proposte-intro", /Nel database\s+non viene salvato niente/
  end

  test "trasmette stato e proposte valide, scartando quelle fuori periodo, senza toccare il database" do
    travel_to Time.zone.local(2026, 10, 27, 10) do
      assert_no_difference "Post.count" do
        post organization_post_suggestions_path(organizations(:creola)), params: { token: @token }
      end
    end
    assert_response :success
    assert_equal({ "started" => true, "events" => organization_post_suggestion_events_path(organizations(:creola), @token) },
                 response.parsed_body, "Claude lavora in background: la richiesta risponde subito")

    assert_includes events, { "type" => "activity", "text" => "Leggo orari_calendario.html" }
    assert_includes events, { "type" => "status", "text" => "Guardo il calendario." }
    proposals = events.select { |e| e["type"] == "proposal" }.map { |e| e["proposal"] }
    assert_equal [ "Auguri di Natale", "Lavoretti" ], proposals.map { |p| p["title"] }
    assert_equal [ "auguri.png" ], proposals.first["files"].map { |f| f["name"] }
    assert_empty proposals.last["files"], "un file fuori dalle cartelle permesse non si allega"
    rejected = events.select { |e| e["type"] == "rejected" }.map { |e| e["text"] }
    assert_match(/fuori dai prossimi tre mesi/, rejected.first)
    assert_match(/proposta-09.json: il file non è JSON valido/, rejected.last)
    assert_includes events, { "type" => "status", "text" => "Ho proposto due post" }
    assert_equal({ "type" => "done", "summary" => "per coprire dicembre.", "error" => nil }, events.last)
    assert_empty @batch.outbox.glob("proposta-*.json"), "i file letti vengono rinominati"
    assert_equal 2, @batch.proposals.size

    total = events.size
    get proposals.first["files"].first["url"]
    assert_response :success

    get organization_post_suggestion_events_path(organizations(:creola), @token), params: { da: 3 }
    assert_equal total - 3, response.parsed_body["events"].size, "si riprende dal numero indicato"
    assert response.parsed_body["finished"]
  end

  test "lasciando la pagina le proposte restano: riaprendo l'elenco, la finestra le ritrova" do
    travel_to(Time.zone.local(2026, 10, 27, 10)) { post organization_post_suggestions_path(organizations(:creola)), params: { token: @token } }
    get organization_posts_path(organizations(:creola))
    assert_select "[data-controller=post-suggestions][data-post-suggestions-resume-value='#{@token}']"

    get organization_posts_path(organizations(:san_michele))
    assert_select "[data-controller=post-suggestions][data-post-suggestions-resume-value='']", 1, "solo nell'organizzazione giusta"

    delete organization_post_suggestion_path(organizations(:creola), @token)
    get organization_posts_path(organizations(:creola))
    assert_select "[data-controller=post-suggestions][data-post-suggestions-resume-value='']"
    get organization_post_suggestion_events_path(organizations(:creola), @token)
    assert_response :not_found
    assert_not PostSuggestionBatch::ROOT.join(@token).exist?, "una lettura dopo l'annullamento non ricrea la cartella"
  end

  test "un giro già in corso non si avvia due volte, e si può fermare" do
    batch_key = PostSuggestionsController.task_key(@token)
    ClaudeTask.inline = false
    blocker = Queue.new
    ClaudeTask.start(batch_key, organization_id: organizations(:creola).id) { blocker.pop }
    post organization_post_suggestions_path(organizations(:creola)), params: { token: @token }
    assert_response :conflict
    assert ClaudeTask.live?(batch_key)
  ensure
    blocker&.push(:fine)
    sleep 0.05 while ClaudeTask.live?(batch_key)
    ClaudeTask.inline = true
  end

  test "approvando, le proposte tenute diventano bozze su Facebook, con i file; poi la cartella sparisce" do
    travel_to(Time.zone.local(2026, 10, 27, 10)) { post organization_post_suggestions_path(organizations(:creola)), params: { token: @token } }
    ids = events.select { |e| e["type"] == "proposal" }.map { |e| e.dig("proposal", "id") }

    assert_difference "Post.count", 1 do
      post organization_approve_post_suggestions_path(organizations(:creola), @token), params: { ids: [ ids.first ] }
    end
    assert_response :success
    assert_equal({ "created" => 1, "redirect" => organization_posts_path(organizations(:creola)) }, response.parsed_body)

    created = Post.order(:id).last
    assert created.draft?
    assert_equal users(:michele), created.user, "le bozze preparate da Claude sono di chi le approva"
    assert_equal "Auguri di Natale", created.title
    assert_equal "Buon Natale!\nDa tutti noi.", created.body
    assert_equal Time.zone.local(2026, 12, 22, 20, 30), created.publish_at
    assert_equal [ "facebook" ], created.social_pages.map(&:platform)
    assert_equal [ "auguri.png" ], created.ordered_media.map { |m| m.filename.to_s }
    assert_not PostSuggestionBatch::ROOT.join(@token).exist?

    follow_redirect! rescue nil
    get organization_posts_path(organizations(:creola))
    assert_select ".flash, .avviso, [class*=notice]", /Creata 1 bozza proposta da Claude/
  end

  test "annulla tutto cancella proposte e file, senza creare niente" do
    travel_to(Time.zone.local(2026, 10, 27, 10)) { post organization_post_suggestions_path(organizations(:creola)), params: { token: @token } }
    assert_no_difference "Post.count" do
      delete organization_post_suggestion_path(organizations(:creola), @token)
    end
    assert_response :no_content
    assert_not PostSuggestionBatch::ROOT.join(@token).exist?
  end

  test "una proposta alla volta: approvata diventa subito una bozza, scartata sparisce con i suoi file" do
    shared = @batch.outbox.join("comune.png").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    only_mine = @batch.outbox.join("solo-mia.png").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    FakeRunner.proposals = [
      { "titolo" => "Auguri di Natale", "data" => "2026-12-22T20:30", "file" => [ shared.to_s, @batch.outbox.join("auguri.png").to_s ] },
      { "titolo" => "Presepe", "data" => "2026-12-18T20:30", "file" => [ shared.to_s, only_mine.to_s ] },
      { "titolo" => "Lavoretti", "data" => "2026-12-03T20:30", "file" => [ shared.to_s ] }
    ]
    creola = organizations(:creola)
    travel_to(Time.zone.local(2026, 10, 27, 10)) { post organization_post_suggestions_path(creola), params: { token: @token } }
    first, second, third = events.select { |e| e["type"] == "proposal" }.map { |e| e.dig("proposal", "id") }

    assert_difference "Post.count", 1 do
      post organization_approve_post_suggestion_path(creola, @token, first)
    end
    created = Post.order(:id).last
    assert_equal({ "title" => "Auguri di Natale", "url" => edit_organization_post_path(creola, created) }, response.parsed_body)
    assert created.draft?
    assert_equal users(:michele), created.user
    assert_equal %w[comune.png auguri.png], created.ordered_media.map { |m| m.filename.to_s }
    assert_not @batch.outbox.join("auguri.png").exist?, "i file usati solo da lei se ne vanno: la bozza ha la sua copia"
    assert shared.exist?, "quelli che servono ad altre proposte restano"

    assert_no_difference("Post.count") { delete organization_discard_post_suggestion_path(creola, @token, second) }
    assert_response :no_content
    assert_not only_mine.exist?, "una proposta scartata porta via le sue grafiche"
    assert shared.exist?

    post organization_approve_post_suggestion_path(creola, @token, first)
    assert_response :not_found, "già decisa: non si crea due volte"
    delete organization_discard_post_suggestion_path(creola, @token, second)
    assert_response :not_found

    get organization_post_suggestion_events_path(creola, @token), params: { da: 0 }
    assert_equal [ third ], response.parsed_body["events"].select { |e| e["type"] == "proposal" }.map { |e| e.dig("proposal", "id") },
                 "riprendendo la finestra, quelle già decise non ricompaiono"

    assert_difference("Post.count", 1) do
      post organization_approve_post_suggestions_path(creola, @token), params: { ids: [ first, second, third ] }
    end
    assert_equal "Lavoretti", Post.order(:id).last.title, "«Crea le bozze» crea solo quelle ancora da decidere"
    assert_not PostSuggestionBatch::ROOT.join(@token).exist?
  end

  test "scartando l'ultima proposta da decidere, poi si chiude la sessione: niente resta su disco" do
    travel_to(Time.zone.local(2026, 10, 27, 10)) { post organization_post_suggestions_path(organizations(:creola)), params: { token: @token } }
    ids = events.select { |e| e["type"] == "proposal" }.map { |e| e.dig("proposal", "id") }
    ids.each { |id| delete organization_discard_post_suggestion_path(organizations(:creola), @token, id) }
    assert_not @batch.outbox.join("auguri.png").exist?
    delete organization_post_suggestion_path(organizations(:creola), @token)
    assert_not PostSuggestionBatch::ROOT.join(@token).exist?
  end

  test "una sessione di proposte non si usa dall'indirizzo di un'altra organizzazione" do
    san_michele = organizations(:san_michele)
    assert_nil PostSuggestionBatch.find(@token, san_michele)

    assert_no_difference("Post.count") do
      post organization_approve_post_suggestions_path(san_michele, @token), params: { ids: [ 1 ] }
    end
    assert_response :not_found
    get organization_post_suggestion_file_path(san_michele, @token, "auguri.png")
    assert_response :not_found
    delete organization_post_suggestion_path(san_michele, @token)
    assert_response :not_found
    post organization_approve_post_suggestion_path(san_michele, @token, 1)
    assert_response :not_found
    delete organization_discard_post_suggestion_path(san_michele, @token, 1)
    assert_response :not_found
    assert @batch.outbox.join("auguri.png").exist?
  end

  test "token e file non validi non passano" do
    post organization_post_suggestions_path(organizations(:creola)), params: { token: "../../etc" }
    assert_response :unprocessable_content

    get organization_post_suggestion_file_path(organizations(:creola), @token, "proposte.json")
    assert_response :not_found
    delete organization_post_suggestion_path(organizations(:creola), "non-un-token")
    assert_response :not_found
  end
end
