require "test_helper"

class ClaudeTranscriptsCleanupTest < ActiveSupport::TestCase
  NOW = Time.zone.local(2026, 12, 16, 10, 0)

  setup do
    @projects = Pathname(Dir.mktmpdir("progetti-claude"))
    AssistantRunner.claude_projects = @projects
    @context_dir = AssistantRunner.project_dir_for(Rails.root.join("test/fixtures/files/contesto")).tap(&:mkpath)
  end

  teardown do
    AssistantRunner.claude_projects = AssistantRunner::CLAUDE_PROJECTS
    FileUtils.rm_rf(@projects)
  end

  # Una trascrizione finta: come parte (claude -p dall'app, oppure Claude Code sul computer) e quanti giorni ha.
  def transcript(dir, entrypoint: "sdk-cli", text: "[Stato attuale del form]\n…\n[Messaggio]\nCiao", age: 3.days, folder: false)
    dir.mkpath
    id = SecureRandom.uuid
    path = dir.join("#{id}.jsonl")
    path.write([ { type: "session-owner", sessionId: id }, { type: "queue-operation", operation: "enqueue", content: text },
                 { type: "user", entrypoint:, message: { role: "user", content: text } } ].map(&:to_json).join("\n"))
    files = dir.join(id)
    if folder
      files.mkpath
      files.join("risultato.txt").write("x")
      FileUtils.touch(files, mtime: (NOW - age).to_time)
    end
    FileUtils.touch(path, mtime: (NOW - age).to_time)
    path
  end

  def chat_dir(token) = AssistantRunner.project_dir_for(AssistantConversation::OUTBOX_ROOT.join(token))

  test "nelle cartelle di lavoro dell'app cancella le sessioni vecchie che nessuna chat usa più, e la cartella vuota" do
    gone_dir = chat_dir(SecureRandom.uuid)
    gone = transcript(gone_dir, folder: true)
    FileUtils.touch(gone_dir, mtime: (NOW - 3.days).to_time)
    conversation = AssistantConversation.create!(organization: organizations(:creola), token: SecureRandom.uuid)
    current = transcript(chat_dir(conversation.token))
    conversation.update!(claude_session_id: current.basename(".jsonl").to_s)
    replaced = transcript(chat_dir(conversation.token))
    recent = transcript(chat_dir(SecureRandom.uuid), age: 2.hours)
    music = transcript(AssistantRunner.project_dir_for(Rails.root.join("tmp/musicoteca")), text: "Scheda del brano")

    removed = ClaudeTranscriptsCleanup.run!(now: NOW)

    assert_equal [ gone, replaced, music ].map(&:to_s).sort, removed.map(&:to_s).sort
    assert_not gone_dir.exist?, "la cartella di una chat cancellata se ne va tutta"
    assert current.exist?, "la sessione di una chat esistente resta"
    assert recent.exist?, "le sessioni dell'ultimo giorno restano"
    assert chat_dir(conversation.token).exist?
    assert AssistantRunner.project_dir_for(Rails.root.join("tmp/musicoteca")).exist?, "la cartella della musicoteca resta"
  end

  test "nelle cartelle di contesto cancella solo le sessioni avviate dall'app, mai quelle di Claude Code sul computer" do
    chat = transcript(@context_dir, folder: true)
    proposals = transcript(@context_dir, text: "[Richiesta]\nOggi è lunedì…")
    computer = transcript(@context_dir, entrypoint: "cli", text: "Ciao Claude! [Messaggio] per te")
    script = transcript(@context_dir, text: "Riassumi questo file")
    young = transcript(@context_dir, age: 3.hours)
    other = transcript(@projects.join("-home-qualcuno-altro-progetto"))

    removed = ClaudeTranscriptsCleanup.run!(now: NOW)

    assert_equal [ chat, proposals ].map(&:to_s).sort, removed.map(&:to_s).sort
    assert_not @context_dir.join(chat.basename(".jsonl").to_s).exist?, "anche i file della sessione"
    assert [ computer, script, young, other ].all?(&:exist?)
    assert @context_dir.exist?
  end

  test "la prova a secco non tocca niente" do
    path = transcript(chat_dir(SecureRandom.uuid))
    assert_equal [ path ], ClaudeTranscriptsCleanup.run!(now: NOW, dry_run: true)
    assert path.exist?
  end
end
