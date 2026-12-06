# Che cosa è cambiato nel contesto di un'organizzazione (i suoi siti, cartelle e file) dall'ultimo giro di proposte.
# Claude lo chiede con `bin/assistant novita` quando vuole orientarsi: è un'informazione, non un elenco di post da fare.
#
# - Un'impronta del contesto, con tutti i suoi elementi insieme: per una cartella, i file (percorso completo) con dimensione
#   e data; per un file, lo stesso; per un sito, le pagine interne raggiungibili dal suo indirizzo, con il loro testo
#   visibile (lette con ContextSite, qualche pagina alla volta).
# - Il confronto è con l'impronta di riferimento, che si aggiorna solo alla fine di un giro di proposte in cui
#   Claude ha guardato le novità (mark_seen!): così una novità non si perde finché qualcuno non l'ha vista.
# - Le impronte stanno in tmp/contesto/<id organizzazione>/ (fuori dalle cartelle in cui Claude può scrivere).
require "find"

class ContextChanges
  # Nei test, una cartella per processo: i test girano in parallelo con le stesse organizzazioni.
  def self.root = Rails.root.join(Rails.env.test? ? "tmp/contesto-test-#{Process.pid}" : "tmp/contesto")
  # Per ogni sito.
  MAX_PAGES = 60
  THREADS = 4
  MAX_FILES = 5_000
  SKIPPED_DIRS = %w[.git node_modules tmp log vendor .bundle].freeze
  MAX_LISTED = 15
  # Chi legge una pagina del sito (organizzazione, indirizzo) → ContextSite::Page; nei test si sostituisce.
  cattr_accessor :page_reader, default: ->(organization, url) { ContextSite.new(organization).page(url) }

  def initialize(organization)
    @organization = organization
  end

  def dir = self.class.root.join(@organization.id.to_s).tap(&:mkpath)
  def reference_path = dir.join("riferimento.json")
  def latest_path = dir.join("ultimo.json")

  # L'impronta del contesto di adesso: { "kind", "taken_at", "items" => { chiave => dati } }, oppure nil se non c'è.
  # «kind» dice da che cosa è fatto il contesto: se cambia (un sito o una cartella in più o in meno), si riparte da capo.
  def snapshot
    sources = @organization.context_sources.reject { |source| source.kind == :mancante }
    return if sources.empty?

    items = {}
    sources.each do |source|
      case source.kind
      when :cartella then items.merge!(folder_items(source.path)) if items.size < MAX_FILES
      when :file then items[source.path.to_s] = file_item(source.path)
      when :sito then items.merge!(site_items(source.url))
      end
    end
    { "kind" => "contesto: #{sources.map(&:url).sort.join(' · ')}", "taken_at" => Time.current.iso8601, "items" => items }
  end

  # Il testo per Claude: l'impronta di adesso si salva come «ultima»; la prima volta diventa anche il riferimento.
  def report
    current = snapshot or return "Per questa organizzazione non c'è un contesto (siti, cartelle o file) da confrontare."
    write(latest_path, current)
    reference = read(reference_path)
    unless reference && reference["kind"] == current["kind"]
      write(reference_path, current)
      return "È la prima volta che si confronta il contesto: da qui in poi saprai che cosa è cambiato da un giro di " \
             "proposte all'altro. Per ora esplora il contesto come al solito."
    end

    describe(reference, current)
  end

  # Fine di un giro di proposte: se Claude ha guardato le novità durante il giro (impronta «ultima» più recente
  # dell'inizio), quella diventa il nuovo riferimento.
  def mark_seen!(since)
    latest = read(latest_path) or return false
    return false if Time.zone.parse(latest["taken_at"].to_s) < since

    write(reference_path, latest)
    true
  end

  private

  def describe(reference, current)
    old_items, new_items = reference["items"], current["items"]
    added = new_items.keys - old_items.keys
    removed = old_items.keys - new_items.keys
    changed = (new_items.keys & old_items.keys).reject { |key| new_items[key]["impronta"] == old_items[key]["impronta"] }
    since = I18n.l(Time.zone.parse(reference["taken_at"]), format: "%-d %B %Y, %H:%M")
    head = "Novità nel contesto dal #{since}, l'ultimo giro di proposte in cui le hai guardate."
    return "#{head}\nNessuna novità: niente di nuovo, cambiato o tolto." if added.empty? && removed.empty? && changed.empty?

    lines = [ head,
              "Sono informazioni per orientarti, non un elenco di post da fare: decidi tu se qualcosa merita un post, " \
              "accanto a tutto il resto (vedi le istruzioni). Per i dettagli apri le pagine o i file." ]
    lines += section("Nuovi", added) { |key| entry(key, without_boilerplate(new_items[key]["testo"], new_items)) }
    lines += section("Cambiati", changed) { |key| entry(key, new_sentences(old_items[key]["testo"], new_items[key]["testo"])) }
    lines += section("Tolti", removed) { |key| "- #{key}" }
    lines.join("\n")
  end

  def section(title, keys, &block)
    return [] if keys.empty?

    shown = keys.sort.first(MAX_LISTED).map(&block)
    shown << "- … e altri #{keys.size - MAX_LISTED}" if keys.size > MAX_LISTED
    [ "#{title}:", *shown ]
  end

  def entry(key, text)
    text.present? ? "- #{key}: «#{text.squish.truncate(220)}»" : "- #{key}"
  end

  # Il testo di una pagina senza menu e piè di pagina: le parole iniziali e finali uguali ad almeno altre due pagine.
  def without_boilerplate(text, items)
    words = text.to_s.split
    others = items.values.map { |item| item["testo"].to_s.split }.reject { |other| other == words }
    return text.to_s if others.size < 2

    shared = ->(a, b) { a.zip(b).take_while { |x, y| x == y }.size }
    head = others.map { |other| shared.(words, other) }.sort.reverse[1].to_i
    tail = others.map { |other| shared.(words.reverse, other.reverse) }.sort.reverse[1].to_i
    middle = words[head...(words.size - tail)]
    middle.present? ? middle.join(" ") : text.to_s
  end

  # Le frasi che ci sono adesso e prima non c'erano (il resto della pagina, menu e piè di pagina compresi, è uguale).
  def new_sentences(old_text, new_text)
    split = ->(text) { text.to_s.split(/(?<=[.!?])\s+|\n+/).map(&:squish).reject(&:blank?) }
    (split.(new_text) - split.(old_text)).join(" ")
  end

  # I file di una cartella, con il percorso completo (le cartelle di contesto possono essere più d'una).
  def folder_items(root)
    base = Pathname(root)
    items = {}
    base.find do |path|
      name = path.basename.to_s
      if path.directory? && path != base && (name.start_with?(".") || SKIPPED_DIRS.include?(name))
        Find.prune
      elsif path.file? && !name.start_with?(".")
        items[path.to_s] = file_item(path)
        break if items.size >= MAX_FILES
      end
    end
    items
  end

  def file_item(path)
    stat = path.stat
    { "impronta" => "#{stat.size}-#{stat.mtime.to_i}", "testo" => nil }
  end

  # Le pagine di un sito raggiungibili dal suo indirizzo di contesto, qualche pagina alla volta (con Chrome per i siti
  # fatti in JavaScript). Una pagina che non si riesce a leggere si salta.
  def site_items(start)
    items = {}
    queue = [ start ]
    seen = Set.new
    until queue.empty? || seen.size >= MAX_PAGES
      batch = queue.shift(THREADS).reject { |url| seen.include?(url) }.first(MAX_PAGES - seen.size)
      batch.each { |url| seen << url }
      pages = batch.map { |url| Thread.new { page_reader.call(@organization, url) rescue nil } }.map(&:value)
      pages.compact.each do |page|
        text = page.text.to_s.squish
        items[page.url] = { "impronta" => Digest::SHA256.hexdigest(text), "testo" => text }
        page.links.each { |link| queue << link unless seen.include?(link) || queue.include?(link) }
      end
    end
    items
  end

  def read(path)
    JSON.parse(path.read)
  rescue Errno::ENOENT, JSON::ParserError
    nil
  end

  def write(path, data)
    tmp = path.sub_ext(".tmp")
    tmp.write(data.to_json)
    tmp.rename(path)
  end
end
