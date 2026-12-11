# Ripristino completo da un backup di AppBackup: database e file di Active Storage insieme, in modo che ogni record
# ritrovi le sue foto, i suoi video e le sue musiche. Si lancia con bin/rails backup:restore, a server fermo.
#
# 1. controlla il backup (manifest, dump leggibile, cartella storage);
# 2. se il database c'è, fa prima un backup di sicurezza dello stato attuale («_prima-del-ripristino»), che non viene
#    mai cancellato dalla rotazione: se il ripristino era sbagliato, si torna indietro ripristinando quello;
# 3. se il database non c'è (disastro, macchina nuova) lo crea; poi lo riempie con pg_restore --clean in una sola
#    transazione: o tutto o niente;
# 4. rende storage/ identica a quella del backup (rsync --delete: i file in più si tolgono);
# 5. controlla che ogni blob del database ritrovato abbia il suo file.
#
# Dopo: bin/rails db:migrate (se il codice è più nuovo del backup) e riavvio del server. I token dei social si
# leggono solo con lo stesso config/master.key del momento del backup.
class AppRestore
  Result = Data.define(:backup, :safety, :blobs, :missing_files)

  def initialize(backup, folder: AppBackup.folder, storage_root: AppBackup.storage_root,
                 config: ActiveRecord::Base.connection_db_config, safety_backup: true, out: $stdout)
    @backup = Pathname(backup)
    @folder = Pathname(folder)
    @storage_root = Pathname(storage_root)
    @config = config
    @safety_backup = safety_backup
    @out = out
  end

  def call
    check!
    safety = safety_backup
    restore_database
    restore_storage
    missing = missing_files
    say(missing.any? ? "Attenzione: #{missing.size} file di record mancano anche nel backup (#{missing.first(5).join(', ')}…)." :
                       "Controllo: ogni file del database è al suo posto.")
    Result.new(backup: @backup, safety:, blobs: blob_keys.size, missing_files: missing)
  end

  private

  def dump = @backup.join(AppBackup::DUMP)

  def database = @config.database

  def run!(*command, what:) = AppBackup.run!(*command, what:, env: AppBackup.connection_env(@config))

  def check!
    raise AppBackup::Error, "#{@backup} non esiste" unless @backup.directory?
    raise AppBackup::Error, "#{@backup} non è un backup completo: manca #{AppBackup::MANIFEST}" unless @backup.join(AppBackup::MANIFEST).file?
    raise AppBackup::Error, "nel backup manca #{AppBackup::DUMP}" unless dump.file?
    raise AppBackup::Error, "nel backup manca la cartella #{AppBackup::STORAGE}" unless @backup.join(AppBackup::STORAGE).directory?

    run!("pg_restore", "--list", dump.to_s, what: "la lettura del dump")
  end

  def database_exists? = AppBackup.database_exists?(@config)

  def safety_backup
    unless database_exists?
      say("Il database #{database} non c'è: niente backup di sicurezza, lo creo.")
      return
    end
    return unless @safety_backup

    say("Backup di sicurezza dello stato attuale…")
    result = AppBackup.new(folder: @folder, keep: nil, label: "prima-del-ripristino", storage_root: @storage_root,
                           config: @config).call
    say("  #{result.path}")
    result.path
  end

  def restore_database
    unless database_exists?
      run!("createdb", *AppBackup.connection_args(@config), database, what: "la creazione del database #{database}")
    end
    # La connessione dell'app (se è lo stesso database) non deve tenere niente aperto durante pg_restore.
    ActiveRecord::Base.connection_pool.disconnect!
    say("Ripristino il database #{database} da #{dump.relative_path_from(@backup.dirname)}…")
    run!("pg_restore", "--clean", "--if-exists", "--no-owner", "--no-acl", "--single-transaction", "--exit-on-error",
         *AppBackup.connection_args(@config), "--dbname=#{database}", dump.to_s, what: "pg_restore")
  end

  def restore_storage
    say("Ripristino i file in #{@storage_root}…")
    @storage_root.mkpath
    run!("rsync", "-a", "--delete", "--exclude=/.keep", "#{@backup.join(AppBackup::STORAGE)}/", "#{@storage_root}/",
         what: "la copia dei file con rsync")
  end

  def blob_keys = @blob_keys ||= AppBackup.blob_keys(@config)

  def missing_files = blob_keys.reject { |key| AppBackup.blob_path(@storage_root, key).file? }

  def say(message)
    @out.puts(message)
    true
  end
end
