# Comandi di sola lettura per l'assistente della chat: gli fanno vedere i post nel database
# senza dargli modo di modificarli. Valgono per l'organizzazione della chat (TINYTALES_ORGANIZATION_ID,
# impostata da AssistantRunner); da terminale si può omettere se ce n'è una sola.
namespace :assistant do
  def assistant_organization
    Organization.lookup!(ENV[AssistantRunner::ORGANIZATION_ENV])
  rescue ActiveRecord::RecordNotFound => e
    abort "Organizzazione non trovata. #{e.message}"
  end

  desc "Elenco dei post e delle storie (per l'assistente): id, tipo, stato, data, titolo"
  task posts: :environment do
    assistant_organization.posts.newest_first.each do |post|
      date = post.publish_at ? I18n.l(post.publish_at, format: :short) : "senza data"
      puts [ post.id, post.story? ? "storia" : "post", post.status, date, post.title ].join(" | ")
    end
  end

  desc "Le statistiche lette dai social, pagine e contenuti pubblicati (per l'assistente)"
  task statistiche: :environment do
    puts StatsDigest.new(assistant_organization)
  end

  desc "Controlla la proposta di piano editoriale scritta da Claude, senza salvarla (per l'assistente): FILE=…/piano.json"
  task piano: :environment do
    path = Pathname(ENV.fetch("FILE", "")).expand_path
    abort "Il file dev'essere piano.json o bilancio.md nella cartella di lavoro della chat." unless
      [ PlanProposal::FILE, PlanFinalReport::FILE ].include?(path.basename.to_s) && path.to_s.start_with?("#{AssistantConversation::OUTBOX_ROOT}/")
    abort "File non trovato: #{path}" unless path.file?
    if path.basename.to_s == PlanFinalReport::FILE
      errors = PlanFinalReport.check(path.read)
      if errors.empty?
        puts "Bilancio valido. L'app lo salverà alla fine della tua risposta."
      else
        puts "Bilancio NON valido. Da correggere:"
        errors.each { |error| puts "- #{error}" }
        exit 1
      end
      next
    end
    plan = assistant_organization.editorial_plans.still_open.first
    abort "Nessun piano in preparazione o in corso per questa organizzazione." unless plan

    proposal = plan.active? ? PlanRevision.read(plan, path) : PlanProposal.read(plan, path)
    if proposal.valid? && plan.active?
      puts "Modifiche valide: #{proposal.summary}. L'app le mostrerà alla persona alla fine della tua risposta, da applicare o scartare."
    elsif proposal.valid?
      puts "Proposta valida: #{proposal.summary}. L'app la mostrerà alla persona alla fine della tua risposta."
    else
      puts "Proposta NON valida. Da correggere:"
      proposal.errors.each { |error| puts "- #{error}" }
      exit 1
    end
  end

  desc "Un post completo in JSON (per l'assistente): bin/rails assistant:post ID=12"
  task post: :environment do
    post = assistant_organization.posts.includes(publications: :social_page).find(ENV.fetch("ID"))
    data = {
      id: post.id, kind: post.story? ? "storia" : "post", title: post.title, status: post.status,
      publish_at: post.publish_at&.iso8601, body: post.body, notes: post.notes,
      social_pages: post.publications.map { |p| { name: p.social_page.name, platform: p.social_page.platform,
                                                   online: p.on_social?, url: p.remote_url, error: p.sync_error } },
      media: post.ordered_media.map { |m| { filename: m.filename.to_s, content_type: m.content_type,
                                             path: ActiveStorage::Blob.service.path_for(m.blob.key) } }
    }
    puts JSON.pretty_generate(data)
  rescue KeyError
    abort "Indica il post: bin/rails assistant:post ID=12"
  rescue ActiveRecord::RecordNotFound
    abort "Nessun post con id #{ENV['ID']}."
  end

  desc "I brani della musicoteca utilizzabili, con la loro scheda (per l'assistente)"
  task musica: :environment do
    puts assistant_organization.music_tracks.assistant_listing
  end

  desc "Che cosa è cambiato nel contesto dell'organizzazione dall'ultimo giro di proposte (per l'assistente)"
  task novita: :environment do
    puts ContextChanges.new(assistant_organization).report
  end

  desc "Le immagini e 4 fotogrammi dei video degli ultimi post in un foglio (per l'assistente): CARTELLA=/percorso"
  task galleria: :environment do
    puts VisualGallery.new(assistant_organization).sheet!(ENV.fetch("CARTELLA"))
  rescue KeyError
    abort "Indica la cartella di lavoro: bin/rails assistant:galleria CARTELLA=/percorso"
  rescue VisualGallery::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Trasforma in immagine una grafica scritta in HTML e CSS: PAGINA=/percorso/_grafica.html USCITA=nome.jpg [FORMATO=4:5] [TRASPARENTE=1]"
  task grafica: :environment do
    # Contesto, risorse, allegati dei post e cartella di lavoro: gli stessi file ammessi per i video.
    VideoSetup.apply!(assistant_organization)
    graphic = Assistant::Graphic.new(ENV.fetch("PAGINA"), ENV.fetch("USCITA"), ENV.fetch("FORMATO", "4:5"),
                                     transparent: ENV["TRASPARENTE"] == "1")
    puts graphic.render!.summary
  rescue KeyError
    abort "Indica pagina e file da creare: bin/assistant grafica /percorso/_grafica.html nome.jpg [4:5|verticale|quadrato] [trasparente]"
  rescue Assistant::Graphic::Error, Assistant::Video::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Monta un video dalla ricetta di Claude: bin/rails assistant:video RICETTA=/percorso/_video.json"
  task video: :environment do
    # Brani della musicoteca per numero e allegati dei post: li trova l'app.
    VideoSetup.apply!(assistant_organization)
    video = Assistant::Video.new(ENV.fetch("RICETTA"))
    video.render!
    puts video.summary
  rescue KeyError
    abort "Indica la ricetta: bin/rails assistant:video RICETTA=/percorso/_video.json"
  rescue Assistant::Video::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Oscura i volti di uno spezzone video: bin/rails assistant:oscura_video RICETTA=/percorso/_oscura.json"
  task oscura_video: :environment do
    # Le stesse cartelle ammesse per i video: contesto, allegati dei post, cartella di lavoro.
    VideoSetup.apply!(assistant_organization)
    blur = Assistant::FaceBlur.new(ENV.fetch("RICETTA"))
    blur.render!
    puts blur.summary
  rescue KeyError
    abort "Indica la ricetta: bin/rails assistant:oscura_video RICETTA=/percorso/_oscura.json"
  rescue Assistant::Video::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Foto e video della pagina Facebook dell'organizzazione (per l'assistente): elenco, anteprime o scaricamento"
  task facebook: :environment do
    media = FacebookMedia.new(assistant_organization.social_page(:facebook))
    ids = ENV.fetch("IDS", "").split(",")
    case ENV["AZIONE"]
    when nil, "" then puts media.listing
    when "anteprime" then puts media.previews!(ENV.fetch("CARTELLA"), ids)
    when "scarica"
      saved = media.download!(ENV.fetch("CARTELLA"), ids)
      puts "Scaricati nella cartella di lavoro:", *saved.map { |path| "- #{path}" }
    else abort "AZIONE sconosciuta: #{ENV['AZIONE']}"
    end
  rescue KeyError
    abort "Indica la cartella di lavoro: CARTELLA=/percorso"
  rescue FacebookMedia::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Foto e video dell'account Instagram dell'organizzazione (per l'assistente): elenco, anteprime o scaricamento"
  task instagram: :environment do
    media = InstagramMedia.for(assistant_organization)
    ids = ENV.fetch("IDS", "").split(",")
    case ENV["AZIONE"]
    when nil, "" then puts media.listing
    when "anteprime" then puts media.previews!(ENV.fetch("CARTELLA"), ids)
    when "scarica"
      saved = media.download!(ENV.fetch("CARTELLA"), ids)
      puts "Scaricati nella cartella di lavoro:", *saved.map { |path| "- #{path}" }
    else abort "AZIONE sconosciuta: #{ENV['AZIONE']}"
    end
  rescue KeyError
    abort "Indica la cartella di lavoro: CARTELLA=/percorso"
  rescue FacebookMedia::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Foto e video dei siti di contesto dell'organizzazione (per l'assistente): una pagina, anteprime o scaricamento"
  task sito: :environment do
    site = ContextSite.new(assistant_organization)
    page = ENV.fetch("PAGINA")
    numbers = ENV.fetch("NUMERI", "").split(",")
    case ENV["AZIONE"]
    when "pagina" then puts site.listing(page)
    when "aspetto" then puts site.appearance!(ENV.fetch("CARTELLA"), page)
    when "anteprime" then puts site.previews!(ENV.fetch("CARTELLA"), page, numbers)
    when "scarica"
      saved = site.download!(ENV.fetch("CARTELLA"), page, numbers)
      puts "Scaricati nella cartella di lavoro:", *saved.map { |path| "- #{path}" }
    else abort "AZIONE sconosciuta: #{ENV['AZIONE']}"
    end
  rescue KeyError => e
    abort "Manca #{e.key}: bin/assistant sito pagina URL | sito anteprime|scarica CARTELLA URL N…"
  rescue ContextSite::Error, FacebookMedia::Error => e
    abort "Errore: #{e.message}"
  end

  desc "Una volta sola: porta in Active Storage i file delle chat ancora nelle cartelle tmp/assistant/<token>"
  task import_files: :environment do
    AssistantConversation.find_each do |conversation|
      next unless AssistantConversation::OUTBOX_ROOT.join(conversation.token).directory?

      imported, skipped = conversation.import_legacy_files!
      puts "#{conversation.token} (post #{conversation.post_id || "nuovo"}): #{imported.size} file importati" \
           "#{", tralasciati: #{skipped.sort.join(", ")}" if skipped.any?}"
    end
  end

  desc "Cancella le chat di post nuovi mai salvati, ferme da più di GIORNI (predefinito 30, come all'avvio dell'app), con i loro file"
  task cleanup: :environment do
    days = Integer(ENV.fetch("GIORNI", AssistantConversation::ORPHAN_RETENTION.in_days.to_i.to_s))
    tokens = AssistantConversation.cleanup_orphans!(older_than: days.days)
    puts "Chat senza post ferme da più di #{days} giorni eliminate: #{tokens.size}"
    tokens.each { |token| puts "- #{token}" }
  end
end
