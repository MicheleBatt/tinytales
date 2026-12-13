# Una sessione di «Proponi con Claude»: le proposte di post e storie che Claude prepara in background.
# Finché la persona non le approva restano fuori dal database, in tmp/proposte/<token>:
# un file proposte.json e i file (grafiche, foto) da allegare.
# Approvando, quelle tenute diventano bozze vere; annullando, la cartella viene cancellata.
# Si può anche decidere una proposta alla volta: approvata diventa subito una bozza, scartata sparisce
# con i suoi file; nell'elenco resta segnata (state), così gli id non si riusano e riprendendo la finestra
# non ricompare.
class PostSuggestionBatch
  class InvalidProposal < StandardError; end

  ROOT = Rails.root.join("tmp/proposte")
  TOKEN_FORMAT = /\A[a-f0-9-]{36}\z/
  MAX_PROPOSALS = 12
  HORIZON = 3.months
  MEDIA = /\.(jpe?g|png|gif|webp|mp4|mov|m4v|webm)\z/i
  # Il file, nella cartella della sessione, con l'id dell'organizzazione a cui appartiene.
  OWNER_FILE = "organizzazione"

  attr_reader :token, :organization

  # Una sessione appartiene all'organizzazione da cui è partita: da un'altra non si trova.
  def self.find(token, organization)
    return unless token.to_s.match?(TOKEN_FORMAT)

    batch = new(token, organization)
    batch if batch.owned?
  end

  def initialize(token, organization)
    raise ArgumentError, "token non valido" unless token.to_s.match?(TOKEN_FORMAT)

    @token = token.to_s
    @organization = organization
  end

  # La cartella nasce segnata con l'organizzazione che l'ha creata, e resta sua.
  def owned? = outbox.join(OWNER_FILE).read.strip == organization.id.to_s

  # La sessione c'è ancora (non approvata né annullata) ed è di questa organizzazione? Guarda senza creare la cartella.
  def exists?
    owner = ROOT.join(token, OWNER_FILE)
    owner.file? && owner.read.strip == organization.id.to_s
  end

  # La cartella di lavoro: Claude può scriverci, e da qui si servono le anteprime.
  def outbox
    ROOT.join(token).tap do |dir|
      dir.mkpath
      owner = dir.join(OWNER_FILE)
      owner.write(organization.id.to_s) unless owner.exist?
    end
  end

  # Il motore della chat lo usa per riprendere una conversazione: qui si parte sempre da zero.
  def claude_session_id = nil

  def proposals
    file = ROOT.join(token, "proposte.json")
    file.file? ? JSON.parse(file.read) : []
  end

  # Quelle ancora da decidere (non approvate né scartate una per una).
  def pending_proposals = proposals.reject { |p| p["state"] }

  def pending?(id) = pending_proposals.any? { |p| p["id"] == id.to_i }

  # Controlla una proposta arrivata da Claude, copia nella cartella di lavoro i file presi dal sito
  # e la salva. Restituisce la proposta salvata, con il suo id.
  def add(raw, today: Date.current)
    update_proposals { |list| add_to(list, raw, today:) }
  end

  def add_to(list, raw, today:)
    raise InvalidProposal, "raggiunto il massimo di #{MAX_PROPOSALS} proposte" if list.size >= MAX_PROPOSALS

    title = raw["titolo"].to_s.strip
    raise InvalidProposal, "manca il titolo" if title.blank?

    publish_at = parse_time(raw["data"])
    raise InvalidProposal, "«#{title}»: data mancante o non valida" unless publish_at
    unless publish_at.to_date.between?(today, today + HORIZON)
      raise InvalidProposal, "«#{title}»: la data #{I18n.l(publish_at, format: :short)} è fuori dai prossimi tre mesi"
    end

    kind = { "post" => "post", "storia" => "story", "story" => "story" }[raw["tipo"].to_s.strip.downcase]
    raise InvalidProposal, "«#{title}»: tipo mancante o non valido (\"post\" o \"storia\")" if raw["tipo"].present? && kind.nil?

    kind ||= "post"
    slot_id = plan_slot_for(raw["casella"], kind, title)&.id
    files = Array(raw["file"]).filter_map { |path| import_file(path) }.uniq.first(10)
    raise InvalidProposal, "«#{title}»: una storia senza immagini né video" if kind == "story" && files.empty?

    proposal = {
      "id" => (list.map { |p| p["id"] }.max || 0) + 1,
      "kind" => kind,
      "title" => title.truncate(200),
      # Una storia non ha testo.
      "body" => kind == "story" ? "" : raw["testo"].to_s.strip,
      "notes" => raw["note"].to_s.strip,
      "reason" => raw["motivo"].to_s.strip,
      "publish_at" => publish_at.iso8601,
      "files" => files,
      "slot_id" => slot_id
    }.compact
    list << proposal
    proposal
  end
  private :add_to

  # Claude consegna ogni proposta come file JSON nella cartella di lavoro (proposta-01.json, …).
  # Qui si leggono quelli nuovi, nell'ordine dei nomi; una volta letti si rinominano, così non si rileggono.
  # Restituisce, per ciascuno, la proposta salvata oppure il motivo dello scarto.
  def import_pending(today: Date.current)
    outbox.glob("proposta-*.json").sort.map do |path|
      result =
        begin
          raw = JSON.parse(path.read)
          raw.is_a?(Hash) ? add(raw, today:) : "#{path.basename}: non è una proposta"
        rescue JSON::ParserError
          "#{path.basename}: il file non è JSON valido"
        rescue InvalidProposal => error
          error.message
        end
      path.rename(path.dirname.join("_letta-#{path.basename}"))
      result
    end
  end

  def file(name)
    name = File.basename(name.to_s)
    path = outbox.join(name)
    path if name.match?(MEDIA) && path.file? && path.realpath.to_s.start_with?(outbox.realpath.to_s + "/")
  end

  # Crea le bozze delle proposte tenute (nell'ordine di Claude), tutte sulle pagine social abilitate
  # dell'organizzazione, poi cancella la cartella di lavoro. Tutto o niente.
  # Le bozze sono dell'utente che le approva: le ha preparate Claude, ma le ha create lui.
  def approve!(ids, user:)
    ids = Array(ids).map(&:to_i)
    chosen = pending_proposals.select { |p| ids.include?(p["id"]) }
    posts = Post.transaction { chosen.map { |p| create_post(p, user:) } }
    discard!
    posts
  end

  # Una sola proposta diventa subito una bozza; le altre restano da decidere. nil se non è più da decidere.
  def approve_one!(id, user:)
    proposal = pending_proposals.find { |p| p["id"] == id.to_i } or return
    post = create_post(proposal, user:)
    close_proposal(proposal["id"], "approved", post_id: post.id)
    post
  end

  # Scarta una sola proposta, con i file che usava solo lei (grafiche, foto copiate). false se non c'era.
  def discard_one!(id)
    return false unless pending?(id)

    close_proposal(id.to_i, "discarded")
    true
  end

  def discard!
    FileUtils.rm_rf(ROOT.join(token))
    FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(token)) # le regole di ImageMagick di questa sessione
  end

  private

  # La casella del piano in corso che la proposta dice di realizzare: deve esistere, essere ancora senza post
  # ed essere dello stesso tipo (post o storia).
  def plan_slot_for(value, kind, title)
    return if value.blank?

    slot = organization.editorial_plans.find_by(status: "active")&.slots&.find_by(id: value.to_s[/\A\d+\z/])
    raise InvalidProposal, "«#{title}»: la casella #{value} non è nel calendario del piano in corso" unless slot
    raise InvalidProposal, "«#{title}»: la casella #{value} ha già un post" if slot.post_id
    raise InvalidProposal, "«#{title}»: la casella #{value} è #{slot.story? ? 'una storia' : 'un post'}" if slot.kind != kind

    slot
  end

  # Le bozze sono sulle pagine social abilitate dell'organizzazione (Facebook e, se c'è, Instagram), con i file della
  # proposta; quella che realizza una casella del piano esce sui social della casella, e si collega alla casella
  # (se nel frattempo non ne ha già un altro).
  def create_post(proposal, user:)
    slot = EditorialPlanSlot.find_by(id: proposal["slot_id"], post_id: nil) if proposal["slot_id"]
    pages = organization.publishing_pages
    pages = pages.select { |page| slot.platforms.include?(page.platform) }.presence || pages if slot
    post = organization.posts.new(user:, kind: proposal["kind"] == "story" ? "story" : "post", title: proposal["title"], body: proposal["body"].to_s,
                                  notes: proposal["notes"].presence, publish_at: Time.zone.parse(proposal["publish_at"]),
                                  status: :draft, social_pages: pages)
    post.media = proposal["files"].filter_map { |name| file(name) }.map do |path|
      { io: path.open, filename: path.basename.to_s, content_type: Marcel::MimeType.for(path) }
    end
    post.save!
    slot&.update!(post:)
    post
  end

  # Segna la proposta come decisa e cancella i suoi file, tranne quelli che servono ancora ad altre da decidere
  # (una bozza approvata ha già la sua copia dei file).
  def close_proposal(id, state, **extra)
    orphans = []
    update_proposals do |list|
      proposal = list.find { |p| p["id"] == id }
      proposal.merge!("state" => state, **extra.transform_keys(&:to_s))
      still_used = list.reject { |p| p["state"] }.flat_map { |p| p["files"] }
      orphans = proposal["files"] - still_used
    end
    orphans.each { |name| file(name)&.delete }
  end

  # Claude aggiunge proposte da un thread mentre la persona ne decide altre: l'elenco si cambia uno alla volta.
  def update_proposals
    outbox
    File.open(ROOT.join(token, ".proposte.lock"), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      list = proposals
      result = yield list
      ROOT.join(token, "proposte.json").write(JSON.pretty_generate(list))
      result
    end
  end

  def parse_time(value)
    return unless value.to_s.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/)

    Time.zone.parse(value.to_s)
  rescue ArgumentError
    nil
  end

  # Un file può venire dalla cartella di lavoro (grafiche create da Claude) o dal contesto dell'organizzazione
  # (una delle sue cartelle o dei suoi file): in questo secondo caso lo copiamo, così tutto ciò che serve sta in un posto solo.
  def import_file(path)
    path = Pathname(path.to_s.strip)
    return unless path.absolute? && path.file? && path.basename.to_s.match?(MEDIA)

    real = path.realpath.to_s
    return path.basename.to_s if real.start_with?(outbox.realpath.to_s + "/")

    return unless organization.context_path?(real)

    name = path.basename.to_s
    name = "#{path.basename('.*')}-#{SecureRandom.hex(2)}#{path.extname}" if outbox.join(name).exist?
    FileUtils.cp(real, outbox.join(name))
    name
  rescue Errno::ENOENT
    nil
  end
end
