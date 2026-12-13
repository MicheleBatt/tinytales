require "test_helper"
require "rake"

class AssistantTasksTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("assistant:import_files")
    @conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, post: posts(:mensa))
    folder = @conversation.outbox
    @user = @conversation.messages.create!(role: "user", content: "ecco", attachments: [ { "name" => "appunti.txt", "kind" => "testo" } ])
    @first = @conversation.messages.create!(role: "assistant", content: "```proposta:file\n/vecchio/percorso/#{@conversation.token}/grafica.jpg\n```")
    @last = @conversation.messages.create!(role: "assistant", content: "Fatto.")
    folder.join("appunti.txt").write("note")
    folder.join("grafica.jpg").write("JPG")
    folder.join("altra.png").write("PNG")
    folder.join("_sfondo.png").write("tmp")
    folder.join("script.sh").write("convert …")
  end

  teardown { @conversation.clear_outbox! }

  def run_task(name)
    Rake::Task[name].reenable
    capture_io { Rake::Task[name].invoke }.first
  end

  test "l'importazione porta i file nelle chat giuste e salta i file intermedi; rilanciata non duplica" do
    output = run_task("assistant:import_files")
    assert_match(/3 file importati, tralasciati: _sfondo.png, script.sh/, output)
    assert_equal %w[appunti.txt], @user.files.map { |f| f.filename.to_s }
    assert_equal %w[grafica.jpg], @first.files.map { |f| f.filename.to_s }, "sul messaggio che la propone"
    assert_equal %w[altra.png], @last.files.map { |f| f.filename.to_s }, "le altre sull'ultima risposta"

    assert_no_difference -> { ActiveStorage::Attachment.count } do
      run_task("assistant:import_files")
    end
  end

  test "una chat vecchia mandata avanti senza importazione non perde i file: si importano prima di svuotare" do
    known = @conversation.prepare_outbox!
    assert_equal %w[altra.png appunti.txt grafica.jpg], known.keys.sort
    assert_equal %w[grafica.jpg], @first.reload.files.map { |f| f.filename.to_s }
    assert_equal "JPG", @conversation.outbox.join("grafica.jpg").read, "e Claude la ritrova nella cartella"
  end

  test "i comandi per Claude mostrano solo post e brani dell'organizzazione della chat" do
    organizations(:san_michele).music_tracks.create!(title: "Marcia della San Michele", source_url: "https://pixabay.com/music/m-1/",
                                                     license: "CC0", moods: %w[allegra], tempo: "vivace",
                                                     audio: { io: file_fixture("brano.mp3").open, filename: "brano.mp3", content_type: "audio/mpeg" })
    ENV["TINYTALES_ORGANIZATION_ID"] = organizations(:creola).id.to_s
    listing = run_task("assistant:posts")
    assert_includes listing, "Promemoria Open Day"
    assert_not_includes listing, posts(:recita_san_michele).title
    assert_not_includes run_task("assistant:musica"), "Marcia della San Michele"
    assert_includes run_task("assistant:statistiche"), "# Statistiche di «#{organizations(:creola).name}»"

    plan = organizations(:creola).editorial_plans.create!(title: "Prova")
    file = @conversation.outbox.join("piano.json")
    file.write({ titolo: "T", inizio: Date.current.iso8601, fine: (Date.current + 9).iso8601, documento: "D",
                 obiettivi: [ { social: "facebook", misura: "followers", obiettivo: 10 } ],
                 calendario: [ { giorno: (Date.current + 2).iso8601, ora: "18:00", social: [ "facebook" ], formato: "foto", idea: "I" } ] }.to_json)
    ENV["FILE"] = file.to_s
    social_pages(:facebook).page_metrics.create!(measured_on: Date.current, followers: 5)
    assert_match(/Proposta valida: «T»/, run_task("assistant:piano"))
    assert_nil plan.reload.starts_on, "il controllo non salva niente"

    ENV["TINYTALES_ORGANIZATION_ID"] = organizations(:san_michele).id.to_s
    assert_includes run_task("assistant:posts"), posts(:recita_san_michele).title
    assert_includes run_task("assistant:musica"), "Marcia della San Michele"
  ensure
    ENV.delete("TINYTALES_ORGANIZATION_ID")
    ENV.delete("FILE")
  end

  test "la pulizia cancella solo le chat senza post ferme da più del limite (30 giorni, come all'avvio dell'app)" do
    vecchia = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, updated_at: 40.days.ago)
    media = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, updated_at: 20.days.ago)
    recente = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, updated_at: 2.days.ago)
    output = perform_enqueued_jobs { run_task("assistant:cleanup") }

    assert_match(/ferme da più di 30 giorni eliminate: 1/, output)
    assert_match vecchia.token, output
    assert_not AssistantConversation.exists?(vecchia.id)
    assert AssistantConversation.exists?(media.id)
    assert AssistantConversation.exists?(recente.id)
    assert AssistantConversation.exists?(@conversation.id), "quelle legate a un post restano"

    ENV["GIORNI"] = "14"
    assert_match(/ferme da più di 14 giorni eliminate: 1/, perform_enqueued_jobs { run_task("assistant:cleanup") })
    assert_not AssistantConversation.exists?(media.id)
    assert AssistantConversation.exists?(recente.id)
  ensure
    ENV.delete("GIORNI")
  end
end
