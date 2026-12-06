require "test_helper"

# Il contesto dell'organizzazione (context_urls): un elenco, anche vuoto, di siti web, cartelle e file sul disco,
# mescolati come si vuole, da cui Claude impara a conoscerla e prende foto e video per i post.
class OrganizationContextTest < ActiveSupport::TestCase
  setup do
    @base = Pathname(Dir.mktmpdir("contesti"))
    @original_base = Organization.context_base
    Organization.context_base = @base.to_s
    @folder = @base.join("scuola").tap(&:mkpath)
    @organization = organizations(:san_michele)
  end

  teardown do
    Organization.context_base = @original_base
    FileUtils.rm_rf(@base)
  end

  def problems_with(*urls)
    @organization.context_urls = urls
    @organization.valid?
    @organization.errors[:context_urls]
  end

  def problem_with(url) = problems_with(url).first

  test "una cartella esistente, un file o un sito web; i percorsi si ripuliscono" do
    assert_nil problem_with("  #{@folder}/ ")
    assert_equal [ @folder.to_s ], @organization.context_urls
    assert_equal [ @folder.realpath ], @organization.context_folders
    assert_equal [], @organization.context_hosts

    assert_nil problem_with("https://www.sanmichelearcangelo.it/la-scuola/")
    assert_equal [], @organization.context_paths
    assert_equal %w[sanmichelearcangelo.it www.sanmichelearcangelo.it], @organization.context_hosts

    file = @folder.join("brochure.pdf").tap { |path| path.write("pdf") }
    assert_nil problem_with("file://#{file}")
    assert_equal [ file.to_s ], @organization.context_urls, "anche come file://"
    assert_equal [ file.realpath ], @organization.context_files

    assert_nil problem_with("")
    assert_equal [], @organization.context_urls, "le righe vuote si scartano"
    assert_not @organization.context?
  end

  test "più indirizzi, mescolati: tutti validi, senza doppioni, nell'ordine scritto" do
    file = @folder.join("foto.jpg").tap { |path| path.write("x") }
    other = @base.join("archivio").tap(&:mkpath)
    assert_empty problems_with("https://www.sanmichele.it/", @folder.to_s, "", file.to_s, "https://scholasanctimichaeli.org/",
                               "#{other}/", @folder.to_s)
    assert_equal [ "https://www.sanmichele.it/", @folder.to_s, file.to_s, "https://scholasanctimichaeli.org/", other.to_s ],
                 @organization.context_urls
    assert_equal %i[sito cartella file sito cartella], @organization.context_sources.map(&:kind)
    assert_equal [ @folder.realpath, other.realpath ], @organization.context_folders
    assert_equal %w[sanmichele.it www.sanmichele.it scholasanctimichaeli.org www.scholasanctimichaeli.org], @organization.context_hosts
    assert @organization.context_path?(file.realpath)
    assert @organization.context_path?(other.realpath.join("sotto/foto.jpg"))
    assert_not @organization.context_path?(@base.join("altro.jpg"))
  end

  test "ogni indirizzo sbagliato ha il suo errore, che dice quale" do
    problems = problems_with("https://www.sanmichele.it/", "scuola/foto", "ftp://esempio.it", "https://localhost/",
                             "https://utente:password@esempio.it/", @base.join("manca").to_s)
    assert_equal 5, problems.size
    assert_match "«scuola/foto» dev'essere un indirizzo web", problems[0]
    assert_match "«ftp://esempio.it» dev'essere un indirizzo web", problems[1]
    assert_match "«https://localhost/» non è un indirizzo web valido", problems[2]
    assert_match "non è un indirizzo web valido", problems[3]
    assert_match "non esiste", problems[4]
  end

  test "Claude legge tutto: niente cartelle o file di sistema, nascosti, l'app o chi la contiene" do
    assert_match "dentro #{@base.realpath}", problem_with("/etc")
    assert_match "dentro #{@base.realpath}", problem_with("/etc/hostname")
    assert_match "dentro", problem_with(@base.to_s), "non la cartella base stessa"
    assert_match "dentro", problem_with("#{@folder}/../..")
    @base.join(".ssh").mkpath
    assert_match "nascosto", problem_with(@base.join(".ssh").to_s)
    @folder.join(".env").write("SEGRETO=1")
    assert_match "nascosto", problem_with(@folder.join(".env").to_s)

    Organization.context_base = "/"
    assert_match "cartella dell'app", problem_with(Rails.root.to_s)
    assert_match "cartella dell'app", problem_with(Rails.root.parent.to_s)
    assert_match "cartella dell'app", problem_with(Rails.root.join("app").to_s)
    assert_match "cartella dell'app", problem_with(Rails.root.join("config/master.key").to_s)
  end

  test "un collegamento che porta fuori non passa" do
    File.symlink("/etc", @base.join("scorciatoia"))
    assert_match "dentro", problem_with(@base.join("scorciatoia").to_s)
  end

  test "al massimo #{Organization::MAX_CONTEXT_URLS} indirizzi" do
    urls = (1..Organization::MAX_CONTEXT_URLS + 1).map { |n| "https://sito#{n}.example.it/" }
    assert_match "troppi", problems_with(*urls).first
  end

  test "un elemento già accettato non blocca le altre modifiche, anche se nel frattempo è sparito" do
    @organization.update!(context_urls: [ @folder.to_s, "https://www.sanmichele.it/" ])
    FileUtils.rm_rf(@folder)
    assert @organization.update(phone: "049 123 4567")
    assert_equal [], @organization.context_folders
    assert_equal %i[mancante sito], @organization.context_sources.map(&:kind)
  end

  test "le proposte possono allegare foto delle cartelle e dei file di contesto, non di altre cartelle" do
    single = @base.join("altrove").tap(&:mkpath).join("facciata.jpg").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    @organization.update!(context_urls: [ "https://www.sanmichele.it/", @folder.to_s, single.to_s ])
    FileUtils.cp(file_fixture("sample.jpg"), @folder.join("cortile.jpg"))
    FileUtils.cp(file_fixture("sample.jpg"), single.dirname.join("vicino.jpg"))
    batch = PostSuggestionBatch.new(SecureRandom.uuid, @organization)
    outside = Rails.root.join("public/icon.png").to_s

    proposal = batch.add({ "titolo" => "Il cortile", "data" => 1.week.from_now.strftime("%Y-%m-%dT20:30"),
                           "file" => [ @folder.join("cortile.jpg").to_s, single.to_s, single.dirname.join("vicino.jpg").to_s, outside ] })
    assert_equal [ "cortile.jpg", "facciata.jpg" ], proposal["files"], "il file accanto a quello indicato non fa parte del contesto"
    assert batch.outbox.join("cortile.jpg").file?, "il file viene copiato nella cartella di lavoro"
  ensure
    batch&.discard!
  end

  test "i video di Claude possono usare le foto delle cartelle e dei file di contesto della sua organizzazione" do
    photo = @folder.join("cortile.jpg").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    single = @base.join("altrove").tap(&:mkpath).join("facciata.jpg").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    @organization.update!(context_urls: [ @folder.to_s, single.to_s ])
    outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    recipe = outbox.join("_ricetta.json")
    recipe.write(JSON.generate({ "uscita" => "prova.mp4", "scene" => [ { "immagine" => photo.to_s, "durata" => 2 },
                                                                       { "immagine" => single.to_s, "durata" => 2 } ] }))

    VideoSetup.apply!(organizations(:creola))
    assert_raises(Assistant::Video::Error) { Assistant::Video.new(recipe.to_s) }

    VideoSetup.apply!(@organization)
    command = Assistant::Video.new(recipe.to_s).command
    assert_includes command, "file:#{photo.realpath}"
    assert_includes command, "file:#{single.realpath}"
  ensure
    VideoSetup.reset!
    FileUtils.rm_rf(outbox) if outbox
  end
end
