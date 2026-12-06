# Un lavoro di Claude in background (una risposta della chat, un giro di proposte, un'analisi del contesto),
# staccato dalla richiesta del browser che lo avvia:
# - la richiesta risponde subito, e il lavoro prosegue in un thread dell'app anche se la pagina si chiude;
# - ogni evento (attività, testo, proposte, fine) si aggiunge a un registro, una riga JSON per evento,
#   in tmp/claude_tasks (fuori dalle cartelle in cui Claude può scrivere); la pagina lo rilegge a piccoli passi
#   con richieste brevi (events), così il server resta libero per tutto il resto;
# - accanto al registro, lo stato: chi l'ha avviato, per quale organizzazione, a che punto è.
# Il thread non tiene occupato l'esecutore di Rails mentre aspetta Claude (solo nei brevi tratti che usano
# il database, con ClaudeTask.app): così in sviluppo il ricaricamento del codice non blocca l'app.
# Il registro dei lavori vivi è in memoria: il server dell'app è un processo solo.
class ClaudeTask

  KEY = /\A[a-z]+-[a-z0-9-]{1,64}\z/
  # I registri dei lavori finiti si tengono per un po' (per chi riapre la pagina), poi si cancellano.
  KEEP = 2.days
  INTERRUPTED = "Il lavoro si è interrotto: l'app è stata riavviata mentre Claude lavorava."

  # Nei test il lavoro gira subito, nella richiesta stessa: i dati di prova restano nella sua transazione.
  cattr_accessor :inline, default: false

  # Il registro dei lavori vivi sta in config/initializers/claude_tasks.rb, perché sopravviva al ricaricamento del codice.

  class << self
    # La cartella dei registri. Nei test una per processo, calcolata al momento: i test girano in processi paralleli
    # (nati dopo il caricamento della classe) e alcune chiavi, come quella dell'analisi, sono uguali in tutti.
    def root = Rails.root.join(Rails.env.test? ? "tmp/claude_tasks-test-#{Process.pid}" : "tmp/claude_tasks")

    # Avvia il lavoro, se non ce n'è già uno vivo con la stessa chiave; restituisce il ClaudeTask o nil.
    # meta: kind, organization_id, label, url (per la barra «Claude sta lavorando»).
    def start(key, meta = {}, &work)
      task = new(key)
      CLAUDE_TASKS_LOCK.synchronize do
        return nil if CLAUDE_TASKS_LIVE.key?(key)

        task.reset!(meta)
        CLAUDE_TASKS_LIVE[key] = task
      end
      cleanup_old
      inline ? task.perform(&work) : Thread.new { task.perform(&work) }
      task
    end

    def find(key) = (task = new(key)).exists? ? task : nil

    def live?(key) = CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE.key?(key) }

    def live_task(key) = CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE[key] }

    # Ferma il lavoro vivo con questa chiave (il suo runner riceve stop). true se c'era.
    def stop(key)
      task = live_task(key)
      task&.stop!
      task.present?
    end

    # I lavori vivi, con i loro dati, per la barra in testa alla pagina.
    def running(organization_ids)
      CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE.values }.map(&:meta).select { |meta| organization_ids.include?(meta["organization_id"]) }
    end

    # L'ultimo lavoro di un tipo per un'organizzazione (vivo o finito), fra quelli che il blocco accetta.
    def latest(kind, organization_id)
      Dir.glob(root.join("#{kind}-*.json")).map { |path| new(File.basename(path, ".json")) }
         .select { |task| task.meta["organization_id"] == organization_id }
         .sort_by { |task| task.meta["started_at"].to_s }.reverse
         .find { |task| !block_given? || yield(task) }
    end

    # I tratti che usano il database o le classi dell'app, dentro l'esecutore di Rails (brevi).
    def app(&) = Rails.application.executor.wrap(&)

    def forget(key) = CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE.delete(key) }

    private

    def cleanup_old
      Dir.glob(root.join("*.json")).each do |path|
        next if File.mtime(path) > KEEP.ago || live?(File.basename(path, ".json"))

        FileUtils.rm_f([ path, path.sub(/\.json\z/, ".ndjson") ])
      end
    end
  end

  attr_reader :key

  def initialize(key)
    raise ArgumentError, "chiave non valida: #{key}" unless key.to_s.match?(KEY)

    @key = key.to_s
    @write_lock = Mutex.new
  end

  def log_path = self.class.root.join("#{key}.ndjson")
  def meta_path = self.class.root.join("#{key}.json")
  def exists? = meta_path.file?

  def meta
    JSON.parse(meta_path.read)
  rescue Errno::ENOENT, JSON::ParserError
    {}
  end

  def reset!(meta)
    self.class.root.mkpath
    log_path.write("")
    write_meta(meta.transform_keys(&:to_s).merge("key" => key, "state" => "running", "started_at" => Time.current.iso8601))
  end

  # Il runner che fa il lavoro, per poterlo fermare.
  attr_writer :runner

  def stop!
    @stopped = true
    @runner&.stop
  end

  def stopped? = @stopped == true

  def emit(event)
    @write_lock.synchronize do
      @done = true if event[:type].to_s == "done"
      log_path.open("a") { |file| file.write("#{event.to_json}\n") }
    end
  end

  def done? = @done == true

  def perform
    yield self
  rescue StandardError => error
    Rails.logger.error("[ClaudeTask #{key}] #{error.class}: #{error.message}\n#{error.backtrace&.first(5)&.join("\n")}")
    emit(type: "done", error: "errore interno dell'app (#{error.class})") unless done?
  ensure
    emit(type: "done", error: "Claude si è fermato prima di finire.") unless done?
    write_meta(meta.merge("state" => "finished", "finished_at" => Time.current.iso8601))
    self.class.forget(key)
    ActiveRecord::Base.connection_handler.clear_active_connections!(:all) unless inline
  end

  # Gli eventi dal numero from in poi, e se il lavoro è finito. Un lavoro rimasto «in corso» ma non più vivo
  # (l'app è stata riavviata) si chiude con un evento di errore.
  def events(from = 0)
    lines = log_path.file? ? log_path.readlines : []
    list = lines.drop(from.to_i).filter_map { |line| JSON.parse(line) rescue nil }
    finished = meta["state"] == "finished"
    if !finished && !self.class.live?(key)
      list << { "type" => "done", "error" => INTERRUPTED } unless list.any? { |event| event["type"] == "done" }
      finished = true
    end
    { events: list, next: lines.size, finished:, started_at: meta["started_at"] }
  end

  private

  def write_meta(data)
    tmp = meta_path.sub_ext(".tmp")
    tmp.write(data.to_json)
    tmp.rename(meta_path)
  end
end
