require "test_helper"

class AssistantRunnerTest < ActiveSupport::TestCase
  GOLDEN_RULES = [ "### 1. Positività", "### 2. Coerenza", "### 3. Freschezza", "### 4. Branding", "### 5. Engagement",
                   "### 6. Autorevolezza", "### 7. Bellezza" ].freeze

  setup do
    @conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, post: posts(:mensa))
  end

  teardown { FileUtils.rm_rf(@conversation.outbox) }

  def context = Rails.root.join("test/fixtures/files/contesto").realpath

  test "Claude parte dalla cartella di contesto e ha solo i permessi previsti" do
    cmd = AssistantRunner.new(@conversation).command
    allowed = cmd[(cmd.index("--allowedTools") + 1)...cmd.index("--disallowedTools")]

    assert_equal "-p", cmd[1]
    assert_not_includes allowed, "Read", "la lettura non è libera ovunque"
    assert_includes allowed, "Read(/#{context}/**)"
    assert_includes allowed, "Read(/#{Rails.root}/**)"
    assert_includes allowed, "Edit(/#{@conversation.outbox}/**)"
    assert_includes allowed, "Bash(convert:*)"
    assert_includes allowed, "Bash(#{Rails.root.join('bin/assistant')}:*)"
    assert_not allowed.any? { |rule| rule.start_with?("Write") || rule == "Bash" || rule.include?("git") }
    assert_equal "default", cmd[cmd.index("--permission-mode") + 1]
    assert_not_includes cmd, "--resume"
  end

  test "Claude non eredita impostazioni, connettori, strumenti extra né variabili d'ambiente segrete" do
    runner = AssistantRunner.new(@conversation)
    cmd = runner.command
    assert_equal "", cmd[cmd.index("--setting-sources") + 1], "niente permessi dalle impostazioni del sito o della home"
    assert_includes cmd, "--strict-mcp-config"
    assert_includes cmd, "--disable-slash-commands"
    assert_equal "Read,Glob,Grep,Edit,Write,Bash", cmd[cmd.index("--tools") + 1]
    assert_not_includes cmd, "--dangerously-skip-permissions"

    ENV["SEGRETO_DI_PROVA_API_KEY"] = "x"
    env = runner.claude_env
    assert_not env.key?("SEGRETO_DI_PROVA_API_KEY")
    assert_not env.key?("DATABASE")
    assert env.key?("HOME") && env.key?("PATH")
    assert_equal AssistantRunner::POLICY_ROOT.join(@conversation.outbox.basename.to_s).to_s, env["MAGICK_CONFIGURE_PATH"]
    assert_equal organizations(:creola).id.to_s, env["TINYTALES_ORGANIZATION_ID"], "bin/assistant lavora sull'organizzazione della chat"
  ensure
    ENV.delete("SEGRETO_DI_PROVA_API_KEY")
    FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(@conversation.outbox.basename.to_s))
  end

  test "non legge i segreti dell'app né quello che sta fuori da contesto e app" do
    runner = AssistantRunner.new(@conversation)
    cmd = runner.command
    denied = cmd[(cmd.index("--disallowedTools") + 1)..]

    assert_includes denied, "Read(/#{Rails.root}/config/*.key)"
    assert_includes denied, "Read(/#{Rails.root}/config/credentials*)"
    assert_includes denied, "Read(/#{Rails.root}/.env*)"
    assert_includes denied, "Read(//tmp/**)"
    assert_includes denied, "Read(/#{Rails.root}/log/**)"
    outside = runner.outside_paths
    inside = ->(dir, path) { "#{dir}/".start_with?("#{path}/") } # path è dir o una sua cartella superiore
    assert_includes denied, "Read(/#{context}/.env*)"
    readable = [ context, Rails.root ]
    readable.each { |dir| assert_not outside.any? { |path| inside.(dir, path) }, "#{dir} deve restare leggibile" }
    assert_includes outside, File.join(Dir.home, ".ssh") if File.directory?(File.join(Dir.home, ".ssh"))
  end

  test "ImageMagick legge solo le cartelle previste, niente file come testo, e scrive solo nella cartella di lavoro" do
    dir = AssistantRunner.new(@conversation).imagemagick_policy
    policy = dir.join("policy.xml").read
    assert_includes policy, %(pattern="{TEXT,TXT,URL,HTTP,HTTPS,FTP,EPHEMERAL,MSL}")
    assert_includes policy, %(<policy domain="path" rights="none" pattern="/*" />)
    assert_includes policy, %(rights="read|write" pattern="#{@conversation.outbox}/*")
    assert policy.index(%(pattern="*.key")) > policy.index(%(rights="read" pattern="#{context}/*")), "il divieto viene dopo, e vince"
    assert_includes policy, %(<policy domain="delegate" rights="none" pattern="*" />)
    assert_includes policy, "PS,PS2,PS3,EPS"
    assert_includes policy, %(name="temporary-path" value="#{dir.join('tmp')}")
    assert policy.index(%(pattern="*..*")) > policy.index(%(pattern="#{@conversation.outbox}/*")), "niente fughe con ../"
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  test "internet è spento: niente strumenti per il web" do
    runner = AssistantRunner.new(@conversation)
    cmd = runner.command
    assert_not runner.internet?
    assert_not cmd[cmd.index("--tools") + 1].include?("Web")
    assert_not cmd.any? { |arg| arg.start_with?("Web") }
    assert_includes runner.prompt("ciao"), "[Internet: spento]"
  end

  test "con «Internet» acceso: ricerca libera, lettura solo dei siti fidati" do
    runner = AssistantRunner.new(@conversation, internet: true)
    cmd = runner.command
    allowed = cmd[(cmd.index("--allowedTools") + 1)...cmd.index("--disallowedTools")]

    assert_equal "Read,Glob,Grep,Edit,Write,Bash,WebSearch,WebFetch", cmd[cmd.index("--tools") + 1]
    assert_includes allowed, "WebSearch"
    assert_includes allowed, "WebFetch(domain:ioleggoperche.it)"
    assert_includes allowed, "WebFetch(domain:www.ioleggoperche.it)"
    assert_includes allowed, "WebFetch(domain:it.wikipedia.org)"
    assert_not_includes allowed, "WebFetch", "la lettura delle pagine non è libera"
    assert_not allowed.any? { |rule| rule.include?("domain:*") }

    prompt = runner.prompt("cerca")
    assert_includes prompt, "[Internet: acceso per questo messaggio]"
    assert_includes prompt, "ioleggoperche.it"
    assert prompt.index("[Internet") < prompt.index("[Messaggio]")
  end

  test "l'elenco dei siti fidati tiene solo nomi di siti, con e senza www" do
    file = Tempfile.new([ "siti", ".yml" ])
    file.write({ "siti" => [ "Esempio.it", "www.altro.org", "https://con-indirizzo.it/x", "*.jolly.it", "", nil, "sotto.dominio.com" ] }.to_yaml)
    file.close
    assert_equal %w[esempio.it www.esempio.it altro.org www.altro.org sotto.dominio.com www.sotto.dominio.com],
                 AssistantRunner.trusted_sites(file.path)
    assert_equal [], AssistantRunner.trusted_sites("/non/esiste.yml")
  ensure
    file&.unlink
  end

  test "la cartella della sessione di questa chat resta leggibile, quelle delle altre sessioni no" do
    own = SecureRandom.uuid
    other = SecureRandom.uuid
    project = AssistantRunner.new(@conversation).claude_project_dir
    skip "serve la cartella dei progetti di Claude Code" unless project.parent.directory?
    memory_existed = project.join("memory").directory?
    project.join("memory").mkpath
    [ own, other ].each { |id| project.join(id).mkpath }
    @conversation.update!(claude_session_id: own)
    denied = AssistantRunner.new(@conversation).command.then { |cmd| cmd[(cmd.index("--disallowedTools") + 1)..] }

    assert_includes denied, "Read(/#{project.join(other)}/**)"
    assert_not denied.any? { |rule| rule.include?(own) }
    assert_includes denied, "Read(/#{project}/*.jsonl)"
    assert_includes denied, "Read(/#{project.join('memory')}/**)", "la memoria di Claude Code della cartella di contesto no"

    @conversation.update!(claude_session_id: "../memory")
    assert_nil AssistantRunner.new(@conversation).own_session_dir
  ensure
    [ own, other ].each { |id| FileUtils.rm_rf(project.join(id)) if id && project.join(id).basename.to_s == id }
    if project && !memory_existed
      FileUtils.rmdir(project.join("memory")) if project.join("memory").directory? && project.join("memory").empty?
      FileUtils.rmdir(project) if project.directory? && project.empty?
    end
  end

  test "Claude non riceve la memoria di Claude Code: né cartella aggiunta né memoria automatica" do
    runner = AssistantRunner.new(@conversation)
    cmd = runner.command
    assert_not cmd.any? { |arg| arg.to_s.end_with?("/memory") }
    assert_equal false, JSON.parse(cmd[cmd.index("--settings") + 1])["autoMemoryEnabled"]
    assert_equal "1", runner.claude_env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"]
    [ AssistantRunner::INSTRUCTIONS, SuggestionRunner::INSTRUCTIONS ].each { |file| assert_no_match(/memoria del progetto/i, file.read) }
  end

  test "le istruzioni parlano dell'organizzazione e della sua cartella di contesto" do
    prompt = AssistantRunner.new(@conversation).system_prompt
    assert_includes prompt, "«#{organizations(:creola).name}»"
    assert_includes prompt, "la cartella `#{context}`: leggila tutta"
    assert_not_includes prompt, "%{", "nessun segnaposto rimasto"
    assert_equal context, AssistantRunner.new(@conversation).working_dir
  end

  test "le istruzioni sono quelle dell'organizzazione: i suoi dati, icona, logo e payoff, le sue regole" do
    creola = organizations(:creola)
    creola.update_column(:payoff, "Crescere insieme")
    creola.icon.attach(io: file_fixture("sample.jpg").open, filename: "icona.jpg", content_type: "image/jpeg")
    creola.logo.attach(io: file_fixture("sample.jpg").open, filename: "logo.jpg", content_type: "image/jpeg")
    prompt = AssistantRunner.new(@conversation.reload).system_prompt
    assert_includes prompt, "## L'organizzazione"
    assert_includes prompt, "Contatti: email smgoretti@alice.it · telefono +39 334 625 0626."
    assert_includes prompt, "Facebook «#{social_pages(:facebook).name}» (#{social_pages(:facebook).url}), abilitata alla pubblicazione"
    assert_includes prompt, "Instagram «#{social_pages(:instagram).name}»"
    assert_includes prompt, "icona, cioè il simbolo dell'organizzazione: `#{ActiveStorage::Blob.service.path_for(creola.icon.key)}` (JPEG, icona.jpg)."
    assert_includes prompt, "logo completo, con il nome ed eventualmente il payoff: `#{ActiveStorage::Blob.service.path_for(creola.logo.key)}` (JPEG, logo.jpg)."
    assert_includes prompt, "il logo completo quando c'è spazio per firmare per intero"
    assert_includes prompt, "Payoff: «Crescere insieme». È il motto dell'organizzazione"
    assert_includes prompt, "### Istruzioni specifiche di «#{creola.name}»"
    assert_includes prompt, "Pubblichiamo di solito martedì o giovedì alle 20.30."

    other = organizations(:san_michele).assistant_conversations.create!(token: SecureRandom.uuid)
    prompt = AssistantRunner.new(other).system_prompt
    assert_includes prompt, "Sei l'assistente dei post social di «Scuola San Michele Arcangelo»"
    assert_includes prompt, "icona, cioè il simbolo dell'organizzazione: non caricato."
    assert_includes prompt, "Non c'è né l'icona né il logo"
    assert_includes prompt, "Payoff: non indicato."
    assert_includes prompt, "Non ce ne sono ancora."
    [ "Santa Maria Goretti", "Creola", "maestre", "orari_calendario", "#E8654A", "logo_trasparente", "20.30", "scuola dell'infanzia" ].each do |creola_only|
      assert_not_includes prompt, creola_only, "nelle istruzioni generali non resta niente della scuola dell'infanzia"
    end
    assert_not_includes prompt, "%{"
    assert_not_includes prompt, "sito di contesto («", "senza sito di contesto, niente sezione sul sito"
    assert_not_includes prompt, "## Foto e video dei siti di contesto"
  ensure
    FileUtils.rm_rf(other.outbox) if other
  end

  test "le regole d'oro e il profilo comunicativo entrano nelle istruzioni" do
    creola = organizations(:creola)
    prompt = AssistantRunner.new(@conversation).system_prompt
    assert_includes prompt, "## Le regole d'oro"
    GOLDEN_RULES.each { |rule| assert_includes prompt, rule }
    assert_includes prompt, "Mai contenuti negativi, astiosi, polemici"
    assert_includes prompt, "**Mai foto dentro un arco.**"
    assert_includes prompt, "## Volti: sempre oscurati"
    assert_includes prompt, "**mai pubblicare foto o video\ncon volti riconoscibili**"
    assert_includes prompt, '-draw "ellipse 420,330 38,46 0,360" -draw "ellipse 610,345 34,42 0,360" -blur 0x5', "il comando d'esempio arriva intero"
    assert_includes prompt, "circa il 25% della larghezza", "il %% del modello diventa %"
    assert_not_includes prompt, "a meno di dirlo esplicitamente"
    assert_includes prompt, "### Profilo comunicativo di «#{creola.name}»\n\nNon c'è ancora"
    assert_match %r{i caratteri delle grafiche e dei video: prendili dal sito dell'organizzazione, se c'è \(\S+bin/assistant sito aspetto\)}, prompt

    creola.update_columns(communication_profile: "# Profilo\n\n## Tono di voce\nGioioso e tenero.", profile_analyzed_at: Time.zone.local(2026, 11, 30, 16))
    prompt = AssistantRunner.new(@conversation.reload).system_prompt
    assert_match(/L'hai scritto tu analizzando il contesto \(\S* ?30 novembre 2026\)/, prompt)
    assert_includes prompt, "#### Profilo\n\n##### Tono di voce\nGioioso e tenero.", "i titoli del profilo stanno sotto la sua sezione"
    assert prompt.index("### Profilo comunicativo") < prompt.index("### Istruzioni specifiche")
    assert_includes prompt, "Valgono più del profilo comunicativo e delle istruzioni generali."
    assert_includes prompt, "## Grafiche: idea, impatto e bellezza", "le sezioni generali restano riconoscibili"
    assert_includes prompt, "non un modello da ripetere", "le grafiche del profilo sono una tavolozza, non uno stampino"
    assert_includes prompt, "**Logo dell'organizzazione: obbligatorio in ogni immagine nuova**"
    assert_includes prompt, "galleria #{@conversation.outbox}"
    assert_includes prompt, "grafica #{@conversation.outbox}/_grafica-natale.html natale.jpg", "il comando delle grafiche in HTML"
    assert_includes prompt, "#{AssistantRunner::RESOURCES}/grafica.css"
    assert_includes prompt, "**Non scegliere da un elenco di idee**"

    batch = PostSuggestionBatch.new(SecureRandom.uuid, creola)
    proposals = SuggestionRunner.new(batch).system_prompt
    GOLDEN_RULES.each { |rule| assert_includes proposals, rule }
    assert_equal 1, proposals.scan("## Le regole d'oro").size, "una volta sola, anche con le regole delle grafiche della chat"
    assert_includes proposals, "## Volti: sempre oscurati"
    assert_includes proposals, "Gioioso e tenero."
  ensure
    batch&.discard!
  end

  test "l'analisi del contesto: istruzioni proprie, senza il profilo attuale, con più turni" do
    creola = organizations(:creola)
    creola.update_columns(communication_profile: "Profilo vecchio da non ripetere")
    analysis = ContextAnalysis.new(creola)
    runner = ProfileRunner.new(analysis)
    prompt = runner.system_prompt
    assert_includes prompt, "# Analizza il contesto di «#{creola.name}» e scrivi il suo profilo comunicativo"
    GOLDEN_RULES.each { |rule| assert_includes prompt, rule }
    assert_includes prompt, "## Far nascere il desiderio di farne parte"
    assert_includes prompt, "la cartella `#{context}`: leggila tutta"
    assert_includes prompt, "Pubblichiamo di solito martedì o giovedì alle 20.30.", "le istruzioni specifiche valgono anche qui"
    assert_not_includes prompt, "Profilo vecchio da non ripetere"
    assert_not_includes prompt, "%{"
    assert_includes runner.prompt, analysis.outbox.join("profilo.md").to_s
    cmd = runner.command
    assert_equal "150", cmd[cmd.index("--max-turns") + 1]
    assert_includes cmd, "Edit(/#{analysis.outbox}/**)"

    creola.update_column(:context_urls, [ "https://www.scuolainfanziacreola.it/" ])
    prompt = ProfileRunner.new(ContextAnalysis.new(creola.reload, token: analysis.token)).system_prompt
    assert_includes prompt, "sito aspetto"
  ensure
    analysis&.discard!
  end

  test "con un sito come contesto: Claude lo legge anche a internet spento, e solo quello" do
    organizations(:creola).update_column(:context_urls, [ "https://www.scuolainfanziacreola.it/chi-siamo.html" ])
    runner = AssistantRunner.new(@conversation.reload)
    cmd = runner.command
    allowed = cmd[(cmd.index("--allowedTools") + 1)...cmd.index("--disallowedTools")]

    assert_equal "Read,Glob,Grep,Edit,Write,Bash,WebFetch", cmd[cmd.index("--tools") + 1]
    assert_includes allowed, "WebFetch(domain:scuolainfanziacreola.it)"
    assert_includes allowed, "WebFetch(domain:www.scuolainfanziacreola.it)"
    assert_not_includes allowed, "WebSearch"
    assert_not_includes allowed, "WebFetch(domain:it.wikipedia.org)"
    assert_not_includes allowed, "WebFetch"
    assert_not runner.readable_roots.include?(context.to_s)
    assert_equal @conversation.outbox, runner.working_dir
    assert_includes runner.system_prompt, "il sito https://www.scuolainfanziacreola.it/chi-siamo.html: leggilo con WebFetch"
    assert_includes runner.prompt("ciao"), "[Internet: spento, tranne il sito di contesto dell'organizzazione (scuolainfanziacreola.it)"
    assert_includes runner.system_prompt, "## Foto e video dei siti di contesto"
    assert_includes runner.system_prompt, "#{Rails.root.join('bin/assistant')} sito scarica #{@conversation.outbox} 'https://…' 1 2 …"
  end

  test "un contesto misto: più cartelle, un file e più siti, tutti leggibili; un percorso sparito si segnala" do
    extra = Pathname(Dir.mktmpdir("contesto-extra", Dir.home))
    extra.join("foto.jpg").write("x")
    brochure = Pathname(Dir.mktmpdir("contesto-file", Dir.home)).join("brochure.pdf").tap { |file| file.write("pdf") }
    organizations(:creola).update_column(:context_urls, [ context.to_s, "https://www.scuolainfanziacreola.it/", extra.to_s,
                                                          brochure.to_s, "https://scholasanctimichaeli.org/", "#{Dir.home}/non-esiste-#{SecureRandom.hex(4)}" ])
    runner = AssistantRunner.new(@conversation.reload)
    cmd = runner.command
    allowed = cmd[(cmd.index("--allowedTools") + 1)...cmd.index("--disallowedTools")]
    denied = cmd[(cmd.index("--disallowedTools") + 1)..]

    assert_equal context, runner.working_dir, "parte dalla prima cartella"
    assert_includes allowed, "Read(/#{context}/**)"
    assert_includes allowed, "Read(/#{extra.realpath}/**)"
    assert_includes allowed, "Read(/#{brochure.realpath})", "un file si legge da solo, non come cartella"
    added = cmd.each_index.select { |i| cmd[i] == "--add-dir" }.map { |i| cmd[i + 1] }
    assert_includes added, extra.realpath.to_s, "le altre cartelle di contesto si aggiungono"
    %w[scuolainfanziacreola.it www.scuolainfanziacreola.it scholasanctimichaeli.org www.scholasanctimichaeli.org].each do |host|
      assert_includes allowed, "WebFetch(domain:#{host})"
    end
    assert_includes denied, "Read(/#{extra.realpath}/.env*)"

    policy = runner.imagemagick_policy.join("policy.xml").read
    assert_includes policy, %(pattern="#{extra.realpath}/*")
    assert_includes policy, %(pattern="#{brochure.realpath}")

    prompt = runner.system_prompt
    assert_includes prompt, "È fatto di 6 elementi, tutti dello stesso valore"
    assert_includes prompt, "il file `#{brochure.realpath}`: leggilo con Read"
    assert_includes prompt, "il sito https://scholasanctimichaeli.org/: leggilo con WebFetch"
    assert_includes prompt, "in questo momento non si trova"
    assert_includes prompt, "Esaminali tutti a fondo"
    assert_includes prompt, "Le foto e i video dei siti di contesto (scuolainfanziacreola.it, scholasanctimichaeli.org)"
    assert_includes runner.prompt("ciao"), "tranne i siti di contesto dell'organizzazione (scuolainfanziacreola.it, scholasanctimichaeli.org)"
  ensure
    FileUtils.rm_rf(extra) if extra
    FileUtils.rm_rf(brochure.dirname) if brochure
    FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(@conversation.outbox.basename.to_s))
  end

  test "senza contesto Claude legge solo l'app, e lo sa" do
    organizations(:creola).update_column(:context_urls, [])
    runner = AssistantRunner.new(@conversation.reload)
    assert_equal [ Rails.root.to_s ], runner.readable_roots
    assert_equal "Read,Glob,Grep,Edit,Write,Bash", runner.command.then { |cmd| cmd[cmd.index("--tools") + 1] }
    assert_includes runner.system_prompt, "non è indicato un contesto"
    assert_not_includes runner.imagemagick_policy.join("policy.xml").read, "contesto"
  ensure
    FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(@conversation.outbox.basename.to_s))
  end

  test "riprende la sessione di Claude della conversazione" do
    @conversation.update!(claude_session_id: "abc-123")
    cmd = AssistantRunner.new(@conversation).command
    assert_equal "abc-123", cmd[cmd.index("--resume") + 1]
  end

  test "le trascrizioni delle sessioni non scadono, la memoria automatica è spenta, e non passano altre impostazioni" do
    cmd = AssistantRunner.new(@conversation).command
    assert_equal({ "cleanupPeriodDays" => 36_500, "autoMemoryEnabled" => false }, JSON.parse(cmd[cmd.index("--settings") + 1]))
  end

  # Una cartella dei progetti finta, per non toccare quella vera di Claude Code.
  def runner_with_projects(dir)
    AssistantRunner.new(@conversation).tap { |runner| runner.define_singleton_method(:claude_project_dir) { dir } }
  end

  test "con la trascrizione presente la sessione si riprende così com'è" do
    Dir.mktmpdir do |dir|
      @conversation.update!(claude_session_id: "abc-123")
      File.write(File.join(dir, "abc-123.jsonl"), "{}")
      runner = runner_with_projects(Pathname(dir))

      assert_not runner.lost_session?
      assert_nil runner.restart_lost_session!("Ciao")
      assert_equal "abc-123", @conversation.reload.claude_session_id
    end
  end

  test "con la trascrizione persa si riparte con una sessione nuova e la storia della chat" do
    Dir.mktmpdir do |dir|
      @conversation.update!(claude_session_id: "abc-123")
      @conversation.messages.create!(role: "user", content: "Mi fai un'immagine?", created_at: 3.hours.ago)
      @conversation.messages.create!(role: "assistant", content: "Ecco i fuochi d'artificio. " + "x" * 4_000,
                                     created_at: 2.hours.ago)
      2.times { |i| @conversation.messages.create!(role: "user", content: "E i palloncini?", created_at: (100 - i).minutes.ago) }
      2.times { |i| @conversation.messages.create!(role: "user", content: "Ancora più bella?", created_at: (60 - i).minutes.ago) }
      @conversation.messages.create!(role: "user", content: "Ancora più bella?")
      runner = runner_with_projects(Pathname(dir))

      assert runner.lost_session?
      history = runner.restart_lost_session!("Ancora più bella?")
      assert_nil @conversation.reload.claude_session_id
      assert_not_includes runner.command, "--resume"

      assert_includes history, "[Storia della chat]"
      assert_includes history, "--- Persona"
      assert_includes history, "Mi fai un'immagine?"
      assert_includes history, "--- Tu"
      assert_includes history, "… [tagliato]"
      assert_equal 1, history.scan("E i palloncini?").size, "richieste uguali di fila una volta sola"
      assert_not_includes history, "Ancora più bella?", "il messaggio nuovo e le sue copie senza risposta seguono a parte"

      prompt = runner.prompt("Ancora più bella?", [], history:)
      assert_operator prompt.index("[Storia della chat]"), :<, prompt.index("[Messaggio]")
    end
  end

  test "una chat nuova non ha storia da raccontare" do
    assert_not AssistantRunner.new(@conversation).lost_session?
    assert_not_includes AssistantRunner.new(@conversation).prompt("Ciao"), "[Storia della chat]"
  end

  test "le istruzioni contengono la cartella di lavoro e il protocollo delle proposte" do
    prompt = AssistantRunner.new(@conversation).system_prompt
    assert_includes prompt, @conversation.outbox.to_s
    assert_includes prompt, "```proposta:testo"
    assert_includes prompt, Rails.root.join("bin/assistant").to_s
  end

  test "il messaggio arriva con lo stato del form" do
    prompt = AssistantRunner.new(@conversation, form_state: { "title" => "La nostra mensa", "body" => "Ciao",
                                                              "media" => [ "a.jpg" ], "new_files" => [ "b.jpg" ] }).prompt("Accorcia")
    assert_includes prompt, "Post: id #{posts(:mensa).id}"
    assert_includes prompt, "Titolo: La nostra mensa"
    assert_includes prompt, "<<<\nCiao\n>>>"
    assert_includes prompt, "File già allegati, in ordine: a.jpg"
    assert_includes prompt, "Nuovi file scelti, da caricare: b.jpg"
    assert prompt.end_with?("[Messaggio]\nAccorcia\n")
  end

  test "gli allegati arrivano a Claude con il percorso completo" do
    attachments = [ { "name" => "bozza.txt", "original" => "bozza.txt", "kind" => "testo", "size" => 2048 },
                    { "name" => "foto_1.jpg", "original" => "foto 1.jpg", "kind" => "immagine", "size" => 3_500_000 } ]
    prompt = AssistantRunner.new(@conversation).prompt("Usa la bozza", attachments)

    assert_includes prompt, "[File allegati dalla persona a questo messaggio, nella cartella di lavoro]"
    assert_includes prompt, "#{@conversation.outbox.join('bozza.txt')} · testo · 2 KB"
    assert_includes prompt, "#{@conversation.outbox.join('foto_1.jpg')} · immagine · 3,3 MB (originale: foto 1.jpg)"
    assert prompt.index("[File allegati") < prompt.index("[Messaggio]")
  end

  test "senza allegati il messaggio non ha la sezione dei file" do
    assert_not_includes AssistantRunner.new(@conversation).prompt("ciao"), "[File allegati"
  end

  test "il parser trasforma lo stream di Claude Code in eventi per il browser" do
    parser = AssistantRunner::EventParser.new
    lines = [
      { type: "system", subtype: "init", session_id: "s-1" },
      { type: "stream_event", event: { type: "content_block_start", content_block: { type: "text" } } },
      { type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: "Ciao" } } },
      { type: "assistant", message: { content: [ { type: "tool_use", name: "Bash", input: { command: "convert a.jpg b.jpg" } } ] } },
      { type: "stream_event", event: { type: "content_block_start", content_block: { type: "text" } } },
      { type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: "Fatto" } } },
      { type: "result", subtype: "success", is_error: false, result: "Fatto" }
    ]
    events = lines.flat_map { |line| parser.parse(line.to_json) }

    assert_equal [ { type: "session", session_id: "s-1" },
                   { type: "delta", text: "Ciao" },
                   { type: "activity", text: "Preparo l'immagine b.jpg" },
                   { type: "delta", text: "\n\n" },
                   { type: "delta", text: "Fatto" },
                   { type: "done", error: nil } ], events
    assert parser.finished?
    assert_empty parser.parse("non è json")
  end

  test "quando Claude esaurisce i passi lo dice in chiaro e suggerisce di continuare" do
    events = AssistantRunner::EventParser.new.parse({ type: "result", subtype: "error_max_turns", is_error: true }.to_json)

    assert_match "tutti i #{AssistantRunner::MAX_TURNS} passi", events.first[:error]
    assert_match "«continua»", events.first[:error]
  end

  test "i linguaggi video entrano nella sezione Video, mescolati una volta per avvio, in chat e nelle proposte" do
    runner = AssistantRunner.new(@conversation)
    prompt = runner.system_prompt
    assert_includes prompt, "### I linguaggi video\n\n#{VideoLanguages.intro}"
    VideoLanguages.names.each { |name| assert_includes prompt, "### #{name}\n" }
    assert_includes prompt, "«Linguaggio video: … — perché: …»"
    assert_includes prompt, "**il linguaggio serve il messaggio, e fa provare\nl'emozione che avevi scelto?**"
    assert_includes prompt, "Nessun linguaggio appartiene a un'emozione"
    assert_includes prompt, "**Parti dal messaggio e dall'emozione, non da un modello.**"
    assert_not_includes prompt, "Scegli una o due transizioni e usale per tutto il video"
    assert_equal runner.video_languages, runner.video_languages, "lo stesso ordine per tutta la risposta"

    proposals = SuggestionRunner.new(PostSuggestionBatch.new(SecureRandom.uuid, organizations(:creola))).system_prompt
    assert_equal 1, proposals.scan("### I linguaggi video").size
    VideoLanguages.names.each { |name| assert_includes proposals, "### #{name}\n" }
  end

  test "run va fino in fondo con tutti e tre i runner (chat, proposte, analisi), con un Claude finto" do
    fake = file_fixture("claude_finto.sh").to_s
    batch = PostSuggestionBatch.new(SecureRandom.uuid, organizations(:creola))
    analysis = ContextAnalysis.new(organizations(:creola))
    [ AssistantRunner.new(@conversation), SuggestionRunner.new(batch), ProfileRunner.new(analysis) ].each do |runner|
      runner.define_singleton_method(:command) { [ fake ] }
      events = []
      runner.run(runner.instance_of?(AssistantRunner) ? "ciao" : nil) { |event| events << event }
      assert_equal [ { type: "delta", text: "Fatto" }, { type: "done", error: nil } ], events, runner.class.name
    end
  ensure
    batch&.discard!
    analysis&.discard!
  end

  test "proposte e analisi accettano il prompt come lo chiama run, con la storia della chat" do
    batch = PostSuggestionBatch.new(SecureRandom.uuid, organizations(:creola))
    assert_match "[Richiesta]", SuggestionRunner.new(batch).prompt(nil, [], history: nil)
    analysis = ContextAnalysis.new(organizations(:creola))
    assert_match "[Richiesta]", ProfileRunner.new(analysis).prompt(nil, [], history: nil)
  ensure
    batch&.discard!
    analysis&.discard!
  end

  test "i comandi frequenti vengono detti a parole" do
    parser = AssistantRunner::EventParser.new
    say = ->(command) { parser.parse({ type: "assistant", message: { content: [ { type: "tool_use", name: "Bash", input: { command: } } ] } }.to_json).first[:text] }
    assert_equal "Leggo il post 16", say.("#{AssistantRunner::ASSISTANT_BIN} post 16")
    assert_equal "Guardo l'elenco dei post", say.("#{AssistantRunner::ASSISTANT_BIN} posts")
    assert_equal "Controllo un'immagine", say.("identify /tmp/x.png")
    assert_equal "Monto il video (_video-festa.json)", say.("#{AssistantRunner::ASSISTANT_BIN} video /x/_video-festa.json")
    assert_equal "Guardo il video festa.mp4", say.("#{AssistantRunner::ASSISTANT_BIN} fotogrammi /x/festa.mp4 6")
    assert_equal "Sfoglio la musicoteca", say.("#{AssistantRunner::ASSISTANT_BIN} musica")
    assert_equal "Guardo le grafiche dei post recenti, per non ripetermi", say.("#{AssistantRunner::ASSISTANT_BIN} galleria /tmp/x")
    assert_equal "Preparo la grafica natale.jpg", say.("#{AssistantRunner::ASSISTANT_BIN} grafica /tmp/x/_natale.html natale.jpg 4:5")
    assert_equal "Guardo foto e video della pagina Facebook", say.("#{AssistantRunner::ASSISTANT_BIN} facebook")
    assert_equal "Scarico dalla pagina Facebook", say.("#{AssistantRunner::ASSISTANT_BIN} facebook scarica /x 123456")
    web = ->(name, input) { parser.parse({ type: "assistant", message: { content: [ { type: "tool_use", name:, input: } ] } }.to_json).first[:text] }
    assert_equal "Cerco sul web: «festa dei nonni 2026»", web.("WebSearch", { query: "festa dei nonni 2026" })
    assert_equal "Leggo la pagina www.ioleggoperche.it", web.("WebFetch", { url: "https://www.ioleggoperche.it/scuole" })
    assert_equal "Eseguo: ls", say.("ls")
  end

  test "outbox_file accetta solo file della cartella di lavoro" do
    File.write(@conversation.outbox.join("ok.png"), "x")
    assert_equal @conversation.outbox.join("ok.png"), @conversation.outbox_file("ok.png")
    assert_equal @conversation.outbox.join("ok.png"), @conversation.outbox_file("/altro/percorso/ok.png")
    assert_nil @conversation.outbox_file("../../../config/master.key")
    assert_nil @conversation.outbox_file("manca.png")
  end

  test "nella chat di un post Claude sa che prepara un post, e non può fare storie" do
    prompt = AssistantRunner.new(@conversation).system_prompt
    assert_includes prompt, "## Stai lavorando su un post"
    assert_includes prompt, "«Nuova storia»"
    assert_not_includes prompt, "## Stai lavorando su una storia"
    assert_includes AssistantRunner.new(@conversation).prompt("ciao"), "Testo del post:"
  end

  test "nella chat di una storia Claude prepara solo la storia: niente testo, immagini verticali in sequenza" do
    story = organizations(:creola).posts.create!(kind: "story", title: "Ricordiamo la festa", user: users(:michele))
    conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, post: story)
    runner = AssistantRunner.new(conversation, form_state: { kind: "post", body: "un testo" })
    prompt = runner.system_prompt
    assert_includes prompt, "## Stai lavorando su una storia"
    assert_includes prompt, "non usare mai `proposta:testo`"
    assert_includes prompt, "9:16 (1080×1920)"
    assert_not_includes prompt, "## Stai lavorando su un post"
    message = runner.prompt("ciao")
    assert_includes message, "Storia: id #{story.id}"
    assert_includes message, "Testo: nessuno (una storia non ha testo)"
    assert_not_includes message, "un testo"
  ensure
    FileUtils.rm_rf(conversation.outbox) if conversation
  end

  test "una storia nuova, non ancora salvata, si riconosce dallo stato del form" do
    conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid)
    assert AssistantRunner.new(conversation, form_state: { "kind" => "story" }).story?
    assert_not AssistantRunner.new(conversation, form_state: { "kind" => "altro" }).story?
    assert_includes AssistantRunner.new(conversation, form_state: { "kind" => "story" }).prompt("ciao"), "Storia: nuova, non ancora salvata"
  ensure
    FileUtils.rm_rf(conversation.outbox) if conversation
  end
end
