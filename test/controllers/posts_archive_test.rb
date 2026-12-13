require "test_helper"

class PostsArchiveTest < ActionDispatch::IntegrationTest
  SESSION = "0f8c2a1e-5b7d-4c3a-9e6f-1a2b3c4d5e6f".freeze

  setup do
    travel_to Time.zone.local(2026, 11, 16, 10, 0)
    @creola = organizations(:creola)
    @projects = Pathname(Dir.mktmpdir("progetti-claude"))
    AssistantRunner.claude_projects = @projects
    @downloads = Pathname(Dir.mktmpdir("archivi"))
    # L'esportazione scrive in tmp/archivi e cancella solo gli archivi di più di un'ora prima, ma qui l'ora è spostata
    # indietro: gli archivi dei test si tolgono alla fine di ogni test.
    @archives_before = Rails.root.join("tmp", "archivi").glob("*.zip")
  end

  teardown do
    AssistantRunner.claude_projects = AssistantRunner::CLAUDE_PROJECTS
    FileUtils.rm_rf(@projects)
    FileUtils.rm_rf(@downloads)
    (Rails.root.join("tmp", "archivi").glob("*.zip") - @archives_before).each(&:delete)
  end

  # Il post «La nostra mensa» con due immagini, statistiche su Facebook e una chat con Claude (file e trascrizione).
  def prepare_full_post
    post = posts(:mensa)
    image = file_fixture("sample.jpg")
    post.update!(notes: "Chiedere il menù alla cuoca.",
                 media: [ { io: image.open, filename: "mensa.jpg", content_type: "image/jpeg" },
                          { io: image.open, filename: "cuoca.jpg", content_type: "image/jpeg" } ])
    post.update_column(:media_order, post.media_order.reverse) # prima «cuoca.jpg»
    publication = publications(:mensa_facebook)
    publication.update!(remote_id: "1234_555", remote_kind: "feed", synced_at: 1.day.ago, synced_media_order: post.reload.media_order)
    publication.metrics.create!(measured_at: 2.days.ago, remote_id: "1234_555", total_views: 120, total_reach: 80,
                                total_reactions: 9, total_shares: 2, reactions_by_type: { "like" => 7, "love" => 2 })

    conversation = @creola.assistant_conversations.create!(post:, token: SecureRandom.uuid, claude_session_id: SESSION)
    question = conversation.messages.create!(role: "user", content: "Prepara una grafica con questa foto",
                                             attachments: [ { "name" => "foto.jpg", "original" => "Foto.JPG", "kind" => "immagine", "size" => image.size } ])
    question.files.attach(io: image.open, filename: "foto.jpg", content_type: "image/jpeg")
    answer = conversation.messages.create!(role: "assistant", content: "Ecco la grafica: grafica.jpg")
    answer.files.attach(io: image.open, filename: "grafica.jpg", content_type: "image/jpeg")
    transcript = AssistantRunner.transcript_path(conversation)
    transcript.dirname.mkpath
    transcript.write(%({"type":"user","message":"Prepara una grafica"}\n))
    post
  end

  def download(params = {})
    get export_organization_posts_path(@creola, params)
    assert_response :success
    path = @downloads.join("archivio-#{SecureRandom.hex(4)}.zip")
    path.binwrite(response.body)
    path
  end

  def entries(path) = Zip::File.open(path.to_s) { |zip| zip.entries.map(&:name).sort }
  def read(path, name) = Zip::File.open(path.to_s) { |zip| zip.read(name).force_encoding(Encoding::UTF_8) }
  def json(path, name) = JSON.parse(read(path, name))

  def upload(path, organization: @creola)
    post import_organization_posts_path(organization), params: { archivio: Rack::Test::UploadedFile.new(path.to_s, "application/zip") }
  end

  test "nell'elenco «Esporta ZIP» per tutti, collegato ai filtri; «Importa» solo per chi modifica" do
    get organization_posts_path(@creola)
    assert_select "button.bottone-esporta[type=button][form=filtri-post][data-controller=report-export][data-report-export-url-value=?]",
                  export_organization_posts_path(@creola), text: "⤓ Esporta ZIP"
    assert_select "form.form-importa[action=?][enctype='multipart/form-data'][data-turbo-confirm][data-busy-message]", import_organization_posts_path(@creola) do
      assert_select "input[type=file][name=archivio][accept='.zip,application/zip'][hidden]"
      assert_select "button[type=button]", text: "⤒ Importa"
    end

    sign_out :user
    sign_in users(:ospite)
    get organization_posts_path(@creola)
    assert_select "button.bottone-esporta", text: "⤓ Esporta ZIP"
    assert_select "form.form-importa", count: 0
    get export_organization_posts_path(@creola)
    assert_response :success, "anche un ospite può scaricare l'archivio"

    path = @downloads.join("vuoto.zip")
    Zip::File.open(path.to_s, create: true) { |zip| zip.get_output_stream("manifest.json") { |out| out.write("{}") } }
    assert_no_difference("Post.count") { upload(path) }
    assert_redirected_to root_path
  end

  test "l'archivio contiene i post filtrati, in cartelle numerate nell'ordine scelto" do
    path = download(q: { status_eq: "", title_or_body_or_notes_cont: "open day", s: "publish_at asc" })
    assert_match(/attachment; filename="archivio-post-scuola-dell-infanzia-santa-maria-goretti-2026-11-16.zip"/, response.headers["Content-Disposition"])
    assert_equal "application/zip", response.media_type

    manifest = json(path, "manifest.json")
    assert_equal %w[001-2026-10-26-open-day-di-novembre 002-2026-11-18-promemoria-open-day], manifest["posts"]
    assert_equal [ "tinytales-post", 1 ], manifest.values_at("format", "version")
    assert_equal "publish_at asc", manifest["sort"]
    assert_equal [ "testo che contiene «open day»" ], manifest["filters"]
    assert_includes read(path, "LEGGIMI.txt"), "Contiene 2 post, scelti con i filtri: testo che contiene «open day»"

    path = download
    assert_equal %w[001-senza-data-festa-di-natale 002-2026-11-18-promemoria-open-day 003-2026-11-12-la-nostra-mensa 004-2026-10-26-open-day-di-novembre],
                 json(path, "manifest.json")["posts"], "senza ordinamento: come l'elenco, i post senza data per primi"
    assert_not_includes entries(path).join, "recita", "solo i post dell'organizzazione"
  end

  test "ogni post porta dati, file nell'ordine giusto, pagine social con statistiche e chat con i suoi file" do
    prepare_full_post
    path = download(q: { title_or_body_or_notes_cont: "mensa" })
    folder = "001-2026-11-12-la-nostra-mensa"
    assert_equal [ "#{folder}/chat/conversazione.json", "#{folder}/chat/file/001-foto.jpg", "#{folder}/chat/file/002-grafica.jpg",
                   "#{folder}/chat/trascrizione-claude.jsonl", "#{folder}/file/01-cuoca.jpg", "#{folder}/file/02-mensa.jpg",
                   "#{folder}/post.json", "LEGGIMI.txt", "manifest.json" ], entries(path)

    data = json(path, "#{folder}/post.json")
    assert_equal [ "La nostra mensa", "Cosa si mangia alla nostra scuola?", "Chiedere il menù alla cuoca.", "draft", "tinytales" ],
                 data.values_at("title", "body", "notes", "status", "origin")
    assert_equal "michele@esempio.it", data.dig("author", "email")
    assert_equal %w[cuoca.jpg mensa.jpg], data["media"].map { |file| file["filename"] }
    assert_equal file_fixture("sample.jpg").binread, read(path, "#{folder}/file/01-cuoca.jpg").b
    publication = data["publications"].sole
    assert_equal [ "facebook", "1234", "1234_555", [ 0, 1 ] ], publication.values_at("platform", "page_external_id", "remote_id", "synced_media")
    assert_equal [ 120, 80, 9, 2, { "like" => 7, "love" => 2 } ],
                 publication["metrics"].sole.values_at("total_views", "total_reach", "total_reactions", "total_shares", "reactions_by_type")

    chat = json(path, "#{folder}/chat/conversazione.json")
    assert_equal SESSION, chat["claude_session_id"]
    assert_equal %w[user assistant], chat["messages"].map { |message| message["role"] }
    assert_equal [ "Foto.JPG" ], chat["messages"].first["attachments"].map { |a| a["original"] }
    assert_equal [ [ "foto.jpg" ], [ "grafica.jpg" ] ], chat["messages"].map { |m| m["files"].map { |f| f["filename"] } }
    assert_includes read(path, "#{folder}/chat/trascrizione-claude.jsonl"), "Prepara una grafica"
  end

  test "si reimporta tutto da zero, identico; reimportato di nuovo, i post già presenti si saltano" do
    original = prepare_full_post
    path = download(q: { title_or_body_or_notes_cont: "mensa" })
    transcript = AssistantRunner.transcript_path(original.assistant_conversation)
    original.destroy!
    transcript.delete

    assert_difference -> { Post.count } => 1, -> { AssistantMessage.count } => 2, -> { PublicationMetric.count } => 1 do
      upload(path)
    end
    assert_redirected_to organization_posts_path(@creola)
    assert_equal "1 post importato.", flash[:notice]

    post = @creola.posts.find_by!(title: "La nostra mensa")
    assert_equal [ users(:michele), "draft", Time.zone.local(2026, 11, 12, 20, 30), "Chiedere il menù alla cuoca." ],
                 [ post.user, post.status, post.publish_at, post.notes ]
    assert_equal %w[cuoca.jpg mensa.jpg], post.ordered_media.map { |file| file.filename.to_s }
    publication = post.publications.sole
    assert_equal [ social_pages(:facebook), "1234_555", post.ordered_media.map(&:blob_id) ],
                 [ publication.social_page, publication.remote_id, publication.synced_media_order ]
    assert_equal 120, publication.latest_metric.total_views
    conversation = post.assistant_conversation
    assert_not_equal original.assistant_conversation.token, conversation.token, "un indirizzo nuovo per la chat"
    assert_equal SESSION, conversation.claude_session_id
    assert_equal [ %w[foto.jpg], %w[grafica.jpg] ], conversation.messages.map { |m| m.files.map { |f| f.filename.to_s } }
    assert_equal %({"type":"user","message":"Prepara una grafica"}\n), AssistantRunner.transcript_path(conversation).read,
                 "la trascrizione torna dove Claude Code la cerca, per riprendere la chat"

    again = download(q: { title_or_body_or_notes_cont: "mensa" })
    folder = "001-2026-11-12-la-nostra-mensa"
    strip = ->(file) { json(file, "#{folder}/post.json").except("original_id") }
    assert_equal strip.(path), strip.(again), "la nuova esportazione è uguale alla prima"
    assert_equal json(path, "#{folder}/chat/conversazione.json").except("token"), json(again, "#{folder}/chat/conversazione.json").except("token")

    assert_no_difference("Post.count") { upload(path) }
    assert_equal "Nessun post importato. 1 post era già presente ed è stato saltato.", flash[:notice]
  end

  test "in un'altra organizzazione: pagina social della stessa piattaforma, autore che non è membro sostituito, collegamenti già usati tralasciati" do
    prepare_full_post
    path = download(q: { title_or_body_or_notes_cont: "mensa" })
    san_michele = organizations(:san_michele)
    original_transcript = AssistantRunner.transcript_path(posts(:mensa).assistant_conversation)

    assert_difference("san_michele.posts.count") { upload(path, organization: san_michele) }
    post = san_michele.posts.find_by!(title: "La nostra mensa")
    publication = post.publications.sole
    assert_equal social_pages(:san_michele_facebook), publication.social_page
    assert_nil publication.remote_id, "il post sul social è già collegato all'originale: non si collega due volte"
    assert_empty publication.metrics
    assert_includes flash[:warnings].join, "già collegato a un altro post dell'app"
    assert_nil post.assistant_conversation.claude_session_id, "la sessione è ancora dell'originale: la chat ne avrà una nuova"
    assert_equal 2, post.assistant_conversation.messages.count
    assert original_transcript.file?
  end

  test "un programmato che non è più collegato al social torna bozza" do
    path = download(q: { title_or_body_or_notes_cont: "promemoria" })
    posts(:promemoria).destroy!
    publications(:open_day_facebook).update!(remote_id: "1234_888") # il post sul social ora è collegato a un altro
    upload(path)
    post = @creola.posts.find_by!(title: "Promemoria Open Day")
    assert post.draft?
    assert_includes flash[:warnings].join, "era programmato ma non è più collegato al social: è tornato bozza"
  end

  test "archivi non validi: nessun post creato e il motivo detto a parole" do
    not_zip = @downloads.join("finto.zip").tap { |file| file.write("non sono uno zip") }
    assert_no_difference("Post.count") { upload(not_zip) }
    assert_equal "Importazione non riuscita: il file non è un archivio zip valido. Nessun post è stato creato.", flash[:alert]

    other = @downloads.join("altro.zip")
    Zip::File.open(other.to_s, create: true) { |zip| zip.get_output_stream("foto.jpg") { |out| out.write("x") } }
    assert_no_difference("Post.count") { upload(other) }
    assert_match(/non è un archivio di post esportato da TinyTales/, flash[:alert])

    prepare_full_post
    broken = download
    Zip::File.open(broken.to_s) { |zip| zip.remove("003-2026-11-12-la-nostra-mensa/chat/file/002-grafica.jpg") }
    Post.where(organization: @creola).find_each(&:destroy!)
    assert_no_difference("Post.count") { upload(broken) }
    assert_equal "Importazione non riuscita: nell'archivio manca «003-2026-11-12-la-nostra-mensa/chat/file/002-grafica.jpg». " \
                 "Nessun post è stato creato.", flash[:alert]

    post import_organization_posts_path(@creola), params: { archivio: Rack::Test::UploadedFile.new(file_fixture("note.txt").to_s, "text/plain") }
    assert_equal "Scegli un archivio .zip esportato da TinyTales.", flash[:alert]
  end
end
