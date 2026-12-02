require "test_helper"

# Il contesto dell'organizzazione (context_url): una cartella sul disco o un sito web,
# da cui Claude impara a conoscerla e prende foto e video per i post.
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

  def problem_with(url)
    @organization.context_url = url
    @organization.valid?
    @organization.errors[:context_url].first
  end

  test "una cartella esistente, o un sito web; il percorso si ripulisce" do
    assert_nil problem_with("  #{@folder}/ ")
    assert_equal @folder.to_s, @organization.context_url
    assert_equal @folder.realpath, @organization.context_root
    assert @organization.context_folder?

    assert_nil problem_with("https://www.sanmichelearcangelo.it/la-scuola/")
    assert @organization.context_web?
    assert_nil @organization.context_root
    assert_equal %w[sanmichelearcangelo.it www.sanmichelearcangelo.it], @organization.context_hosts

    assert_nil problem_with("")
    assert_nil @organization.context_url
  end

  test "niente indirizzi che non sono una cartella o un sito" do
    assert_match "dev'essere un indirizzo web", problem_with("scuola/foto")
    assert_match "dev'essere un indirizzo web", problem_with("ftp://esempio.it")
    assert_match "non è un indirizzo web valido", problem_with("https://localhost/")
    assert_match "non è un indirizzo web valido", problem_with("https://utente:password@esempio.it/")
    assert_match "non esiste", problem_with(@base.join("manca").to_s)
  end

  test "Claude legge tutta la cartella: niente cartelle di sistema, nascoste, l'app o chi la contiene" do
    assert_match "dentro #{@base.realpath}", problem_with("/etc")
    assert_match "dentro", problem_with(@base.to_s), "non la cartella base stessa"
    assert_match "dentro", problem_with("#{@folder}/../..")
    @base.join(".ssh").mkpath
    assert_match "nascosta", problem_with(@base.join(".ssh").to_s)

    Organization.context_base = "/"
    assert_match "cartella dell'app", problem_with(Rails.root.to_s)
    assert_match "cartella dell'app", problem_with(Rails.root.parent.to_s)
    assert_match "cartella dell'app", problem_with(Rails.root.join("app").to_s)
  end

  test "un collegamento che porta fuori non passa" do
    File.symlink("/etc", @base.join("scorciatoia"))
    assert_match "dentro", problem_with(@base.join("scorciatoia").to_s)
  end

  test "una cartella già accettata non blocca le altre modifiche, anche se nel frattempo è sparita" do
    @organization.update!(context_url: @folder.to_s)
    FileUtils.rm_rf(@folder)
    assert @organization.update(phone: "049 123 4567")
    assert_nil @organization.context_root
  end

  test "le proposte possono allegare foto della cartella di contesto, non di altre cartelle" do
    @organization.update!(context_url: @folder.to_s)
    FileUtils.cp(file_fixture("sample.jpg"), @folder.join("cortile.jpg"))
    batch = PostSuggestionBatch.new(SecureRandom.uuid, @organization)
    outside = Rails.root.join("public/icon.png").to_s

    proposal = batch.add({ "titolo" => "Il cortile", "data" => 1.week.from_now.strftime("%Y-%m-%dT20:30"),
                           "file" => [ @folder.join("cortile.jpg").to_s, outside ] })
    assert_equal [ "cortile.jpg" ], proposal["files"]
    assert batch.outbox.join("cortile.jpg").file?, "il file viene copiato nella cartella di lavoro"
  ensure
    batch&.discard!
  end

  test "i video di Claude possono usare le foto della cartella di contesto della sua organizzazione" do
    @organization.update!(context_url: @folder.to_s)
    photo = @folder.join("cortile.jpg").tap { |path| FileUtils.cp(file_fixture("sample.jpg"), path) }
    outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    recipe = outbox.join("_ricetta.json")
    recipe.write(JSON.generate({ "uscita" => "prova.mp4", "scene" => [ { "immagine" => photo.to_s, "durata" => 2 } ] }))

    VideoSetup.apply!(organizations(:creola))
    assert_raises(Assistant::Video::Error) { Assistant::Video.new(recipe.to_s) }

    VideoSetup.apply!(@organization)
    assert_includes Assistant::Video.new(recipe.to_s).command, "file:#{photo.realpath}"
  ensure
    VideoSetup.reset!
    FileUtils.rm_rf(outbox) if outbox
  end
end
