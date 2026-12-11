# Backup completo dell'app su questa stessa macchina: il database e i file di Active Storage (foto, video, musiche,
# immagini delle chat), insieme, in una cartella per backup. Ripristino: AppRestore. È un primo meccanismo,
# volutamente semplice: se il disco si rompe si perdono anche i backup. Quando l'app avrà un hosting, si copieranno
# anche fuori. Il modello è BackupDbCommand di bat-gestionale.
#
#   backup/                                       (BACKUP_PATH, fuori da git)
#     tinytales_development_2026-12-11_020000/
#       database.dump      pg_dump in formato «custom» (compresso), verificato con pg_restore --list
#       storage/           copia di storage/ con rsync
#       manifest.json      data, database, commit del codice, numeri e file mancanti
#
# - Lo storage si copia con rsync --link-dest: i file uguali al backup precedente diventano collegamenti fisici
#   (hard link) allo stesso file sul disco. Ogni backup è una copia completa, ma occupa spazio solo per i file nuovi.
#   Funziona perché Active Storage non modifica mai un file: ne scrive uno nuovo con una chiave nuova.
# - Prima il database, poi i file: un file caricato nel frattempo resta in più (innocuo); il contrario lascerebbe
#   record senza file. Il manifest elenca comunque i file di record che nel backup mancano.
# - Tutto si scrive in una cartella .partial e si rinomina solo alla fine: niente backup a metà con il nome buono.
# - Si tengono gli ultimi KEEP backup; i più vecchi si cancellano (i file condivisi restano finché servono).
# - Non contiene config/master.key: i token dei social sono cifrati con le chiavi di config/credentials, e dopo un
#   ripristino servono le stesse.
#
# Lo lanciano il server dell'app una volta al giorno (AppBackup.start, config/initializers/app_backup.rb) e, a mano,
# bin/rails backup:create.
class AppBackup
  KEEP = 14
  EVERY = 24.hours
  CHECK_EVERY = 1.hour
  PREFIX = "tinytales"
  DUMP = "database.dump"
  STORAGE = "storage"
  MANIFEST = "manifest.json"

  class Error < StandardError; end

  Result = Data.define(:path, :manifest, :removed)

  def self.folder = Pathname(ENV.fetch("BACKUP_PATH") { Rails.root.join("backup").to_s })

  def self.storage_root = Pathname(ActiveStorage::Blob.service.root)

  def self.enabled? = defined?(Rails::Server) && !Rails.env.test? && ENV["BACKUP"] != "0"

  # Nel server: un thread che ogni ora guarda se l'ultimo backup ha più di un giorno, e allora ne fa uno.
  # All'avvio quindi si fa solo se serve: riavviare spesso il server non moltiplica i backup.
  def self.start
    Thread.new do
      Thread.current.name = "app-backup"
      loop do
        Rails.application.executor.wrap do
          backup = new
          backup.call if backup.due?
        end
      rescue StandardError => error
        Rails.logger.error("[backup] non riuscito: #{error.class}: #{error.message}")
      ensure
        sleep CHECK_EVERY
      end
    end
  end

  # I backup completi presenti, dal più recente.
  def self.list(folder = self.folder)
    Pathname(folder).glob("#{PREFIX}_*").select { |path| path.directory? && !path.extname.in?([ ".partial" ]) && path.join(MANIFEST).file? }
                    .sort_by { |path| path.basename.to_s[/\d{4}-\d\d-\d\d_\d{6}/].to_s }.reverse
  end

  # Il nome è il tipo di backup: «prima-del-ripristino» per quello di sicurezza fatto da AppRestore.
  def initialize(folder: self.class.folder, storage_root: self.class.storage_root, keep: KEEP, now: Time.current,
                 label: nil, config: ActiveRecord::Base.connection_db_config)
    @folder = Pathname(folder)
    @storage_root = Pathname(storage_root)
    @keep = keep
    @now = now
    @label = label
    @config = config
  end

  def backups = self.class.list(@folder)

  def due? = backups.empty? || backups.first.join(MANIFEST).mtime < @now - EVERY

  def call
    @folder.mkpath
    name = [ PREFIX, Rails.env, @now.strftime("%Y-%m-%d_%H%M%S"), @label ].compact.join("_")
    path = @folder.join(name)
    raise Error, "esiste già #{path}" if path.exist?

    partial = @folder.join("#{name}.partial")
    partial.rmtree if partial.exist?
    partial.mkpath
    previous = backups.first
    log(:info, "inizio: #{database} e #{@storage_root} → #{path}")

    keys = blob_keys
    run!("pg_dump", "--format=custom", "--file=#{partial.join(DUMP)}", *self.class.connection_args(@config), database,
         what: "pg_dump", env: self.class.connection_env(@config))
    run!("pg_restore", "--list", partial.join(DUMP).to_s, what: "la verifica del dump con pg_restore --list")
    copy_storage(partial.join(STORAGE), previous&.join(STORAGE))

    manifest = manifest_for(partial, keys)
    partial.join(MANIFEST).write(JSON.pretty_generate(manifest))
    partial.rename(path)

    removed = @keep ? rotate : []
    log(manifest["missing_files"].any? ? :warn : :info,
        "fatto: #{path.basename} (database #{human(manifest['database_size'])}, #{manifest['storage_files']} file)" \
        "#{", #{manifest['missing_files'].size} file di record mancanti" if manifest['missing_files'].any?}" \
        "#{", tolti #{removed.size} backup vecchi" if removed.any?}")
    Result.new(path:, manifest:, removed:)
  ensure
    partial.rmtree if partial&.exist?
  end

  # Gli argomenti di connessione per pg_dump, pg_restore e createdb: in locale PostgreSQL usa l'utente del sistema
  # (peer), quindi host, porta e utente si passano solo se configurati. Usati anche da AppRestore.
  def self.connection_args(config)
    hash = config.configuration_hash
    [ ("--host=#{hash[:host]}" if hash[:host]), ("--port=#{hash[:port]}" if hash[:port]),
      ("--username=#{hash[:username]}" if hash[:username]) ].compact
  end

  def self.connection_env(config)
    password = config.configuration_hash[:password]
    password ? { "PGPASSWORD" => password.to_s } : {}
  end

  # Esegue un comando senza passare dalla shell; se non riesce solleva Error con le ultime righe dell'output.
  def self.run!(*command, what:, env: {})
    output = IO.popen(env, command, err: [ :child, :out ], &:read)
    raise Error, "#{what} non è riuscito: #{output.to_s.strip.lines.last(3).join.strip}" unless $?.success?

    output
  rescue Errno::ENOENT
    raise Error, "#{command.first} non è installato"
  end

  # Le chiavi dei blob salvati su disco, lette con psql dal database di config (non dalla connessione dell'app:
  # così funziona anche su un database appena ripristinato, o su uno di prova).
  def self.blob_keys(config)
    sql = "SELECT key FROM active_storage_blobs WHERE service_name = '#{ActiveStorage::Blob.service.name}'"
    psql(config, sql).lines.map(&:strip).reject(&:empty?)
  end

  # Il database di config esiste?
  def self.database_exists?(config)
    psql(config, "SELECT 1 FROM pg_database WHERE datname = '#{config.database.gsub("'", "''")}'", database: "postgres").strip == "1"
  end

  def self.psql(config, sql, database: config.database, extra: [])
    run!("psql", "--no-psqlrc", "--tuples-only", "--no-align", *extra, *connection_args(config), "--dbname=#{database}",
         "--command=#{sql}", what: "psql", env: connection_env(config))
  end

  # Dove sta, dentro una cartella di storage, il file di un blob (ActiveStorage::Service::DiskService).
  def self.blob_path(root, key) = Pathname(root).join(key[0..1], key[2..3], key)

  private

  def run!(...) = self.class.run!(...)

  def database = @config.database

  def blob_keys = self.class.blob_keys(@config)

  def copy_storage(target, previous)
    target.mkpath
    return unless @storage_root.directory?

    link = previous&.directory? ? [ "--link-dest=#{previous.realpath}" ] : []
    run!("rsync", "-a", *link, "#{@storage_root}/", "#{target}/", what: "la copia di storage con rsync")
  end

  def manifest_for(partial, keys)
    storage = partial.join(STORAGE)
    files = storage.glob("**/*").select(&:file?)
    {
      "created_at" => @now.iso8601,
      "label" => @label,
      "environment" => Rails.env,
      "database" => database,
      "database_size" => partial.join(DUMP).size,
      "storage_root" => @storage_root.to_s,
      "storage_files" => files.size,
      "storage_size" => files.sum(&:size),
      "blobs" => keys.size,
      "missing_files" => keys.reject { |key| self.class.blob_path(storage, key).file? }.first(50),
      "git_commit" => git_commit
    }
  end

  def git_commit
    output = IO.popen([ "git", "-C", Rails.root.to_s, "rev-parse", "--short", "HEAD" ], err: File::NULL, &:read).strip
    $?.success? ? output : nil
  rescue Errno::ENOENT
    nil
  end

  # Tiene gli ultimi @keep backup «normali» e cancella gli altri; restituisce quelli cancellati. Quelli di sicurezza
  # fatti prima di un ripristino non contano e non si cancellano da soli.
  def rotate
    backups.reject { |path| path.basename.to_s.end_with?("_prima-del-ripristino") }.drop(@keep).each(&:rmtree)
  end

  def human(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes)

  def log(level, message) = Rails.logger.public_send(level, "[backup] #{message}")
end
