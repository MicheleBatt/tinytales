require "test_helper"

# Backup e ripristino completi su database di prova creati apposta (non quello dei test, che vive in transazioni):
# un database «sorgente» con una tabella di blob, una cartella di storage finta, e una cartella di backup temporanea.
class AppBackupTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @tmp = Pathname(Dir.mktmpdir("app-backup-test"))
    @folder = @tmp.join("backup")
    @storage = @tmp.join("storage").tap(&:mkpath)
    @databases = []
    @source = scratch_database("sorgente")
    psql(@source, "CREATE TABLE active_storage_blobs (id serial PRIMARY KEY, key text NOT NULL, service_name text NOT NULL)")
    @service = ActiveStorage::Blob.service.name.to_s
    add_blob(@source, @storage, "abcdkey1", "foto della festa")
  end

  teardown do
    @databases.each { |name| system("dropdb", "--if-exists", name, out: File::NULL, err: File::NULL) }
    FileUtils.rm_rf(@tmp)
  end

  test "salva insieme database e file, con il manifest, senza lasciare cartelle a metà" do
    result = backup(Time.zone.local(2026, 12, 11, 9, 30, 5))

    assert_equal "tinytales_test_2026-12-11_093005", result.path.basename.to_s
    assert result.path.join("database.dump").file?
    assert_match "TABLE public active_storage_blobs", IO.popen([ "pg_restore", "--list", result.path.join("database.dump").to_s ], &:read)
    assert_equal "foto della festa", result.path.join("storage/ab/cd/abcdkey1").read
    assert_equal 1, result.manifest["blobs"]
    assert_equal 1, result.manifest["storage_files"]
    assert_empty result.manifest["missing_files"]
    assert_equal result.manifest, JSON.parse(result.path.join("manifest.json").read)
    assert_empty @folder.glob("*.partial")
  end

  test "un file uguale al backup precedente non occupa spazio: è lo stesso file sul disco" do
    first = backup(Time.zone.local(2026, 12, 10, 2))
    add_blob(@source, @storage, "efghkey2", "video nuovo")
    second = backup(Time.zone.local(2026, 12, 11, 2))

    assert_equal first.path.join("storage/ab/cd/abcdkey1").stat.ino, second.path.join("storage/ab/cd/abcdkey1").stat.ino
    assert_equal "video nuovo", second.path.join("storage/ef/gh/efghkey2").read
    assert_not first.path.join("storage/ef/gh/efghkey2").exist?
  end

  test "segnala nel manifest i record il cui file manca già nello storage" do
    psql(@source, "INSERT INTO active_storage_blobs (key, service_name) VALUES ('zzzzperso', '#{@service}')")

    assert_equal [ "zzzzperso" ], backup.manifest["missing_files"]
  end

  test "tiene gli ultimi backup e non cancella mai quelli di sicurezza" do
    (1..3).each { |day| backup(Time.zone.local(2026, 12, day, 2)) }
    safety = backup(Time.zone.local(2026, 12, 4, 2), label: "prima-del-ripristino", keep: nil)
    last = backup(Time.zone.local(2026, 12, 5, 2), keep: 2)

    names = AppBackup.list(@folder).map { |path| path.basename.to_s }
    assert_equal [ last.path.basename.to_s, safety.path.basename.to_s, "tinytales_test_2026-12-03_020000" ], names
    assert_equal "foto della festa", last.path.join("storage/ab/cd/abcdkey1").read, "i file condivisi restano"
  end

  test "serve un backup se non ce ne sono o se l'ultimo ha più di un giorno" do
    now = Time.current
    assert AppBackup.new(folder: @folder, storage_root: @storage, config: @source, now:).due?

    result = backup(now - 2.hours)
    File.utime((now - 2.hours).to_time, (now - 2.hours).to_time, result.path.join("manifest.json"))
    assert_not AppBackup.new(folder: @folder, storage_root: @storage, config: @source, now:).due?

    File.utime((now - 25.hours).to_time, (now - 25.hours).to_time, result.path.join("manifest.json"))
    assert AppBackup.new(folder: @folder, storage_root: @storage, config: @source, now:).due?
  end

  test "se pg_dump non riesce solleva un errore e non lascia niente" do
    config = ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", { adapter: "postgresql", database: "non_esiste_davvero" })

    error = assert_raises(AppBackup::Error) { AppBackup.new(folder: @folder, storage_root: @storage, config:).call }
    assert_match "non è riuscito", error.message
    assert_empty @folder.children
  end

  test "disastro: su una macchina senza database né file ripristina tutto, e ogni record ritrova il suo file" do
    result = backup
    target = scratch_config("disastro") # il database non esiste ancora
    empty_storage = @tmp.join("storage-nuovo")

    restored = AppRestore.new(result.path, folder: @folder, storage_root: empty_storage, config: target, out: StringIO.new).call

    assert_nil restored.safety, "niente da salvare prima"
    assert_equal [ "abcdkey1" ], AppBackup.blob_keys(target)
    assert_equal "foto della festa", empty_storage.join("ab/cd/abcdkey1").read
    assert_empty restored.missing_files
  end

  test "sopra un'app esistente: prima salva lo stato attuale, poi rimette database e file com'erano nel backup" do
    result = backup(Time.zone.local(2026, 12, 10, 2))
    add_blob(@source, @storage, "efghkey2", "aggiunto dopo il backup")
    @storage.join("ab/cd/abcdkey1").delete

    restored = AppRestore.new(result.path, folder: @folder, storage_root: @storage, config: @source, out: StringIO.new).call

    assert_equal [ "abcdkey1" ], AppBackup.blob_keys(@source)
    assert_equal "foto della festa", @storage.join("ab/cd/abcdkey1").read
    assert_not @storage.join("ef/gh/efghkey2").exist?, "i file arrivati dopo il backup si tolgono"
    assert_match "_prima-del-ripristino", restored.safety.basename.to_s
    assert_equal @folder, restored.safety.dirname
    assert_equal "aggiunto dopo il backup", restored.safety.join("storage/ef/gh/efghkey2").read, "lo stato di prima è salvato"
  end

  test "rifiuta una cartella che non è un backup completo" do
    @tmp.join("finto").mkpath
    error = assert_raises(AppBackup::Error) { AppRestore.new(@tmp.join("finto"), folder: @folder, storage_root: @storage, config: @source, out: StringIO.new).call }
    assert_match "manifest.json", error.message
  end

  test "nei test e nei comandi il backup automatico è spento" do
    assert_not AppBackup.enabled?
  end

  private

  def backup(now = Time.current, label: nil, keep: AppBackup::KEEP)
    AppBackup.new(folder: @folder, storage_root: @storage, config: @source, now:, label:, keep:).call
  end

  def scratch_config(name)
    database = "tinytales_backup_test_#{Process.pid}_#{name}"
    @databases << database
    ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", { adapter: "postgresql", database: })
  end

  def scratch_database(name)
    scratch_config(name).tap { |config| assert system("createdb", config.database), "createdb #{config.database}" }
  end

  def psql(config, sql) = AppBackup.psql(config, sql)

  def add_blob(config, root, key, content)
    psql(config, "INSERT INTO active_storage_blobs (key, service_name) VALUES ('#{key}', '#{@service}')")
    AppBackup.blob_path(root, key).tap { |path| path.dirname.mkpath }.write(content)
  end
end
