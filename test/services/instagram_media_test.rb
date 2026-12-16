require "test_helper"

class InstagramMediaTest < ActiveSupport::TestCase
  # Al posto delle Graph API: l'account Instagram legato alla pagina Facebook, con un album, un video e una foto.
  class FakeClient
    attr_reader :calls

    def initialize(account: true)
      @calls = []
      @account = account
    end

    def get(path, params = {})
      @calls << [ path, params ]
      return { "id" => path }.merge(@account ? { "instagram_business_account" => { "id" => "9001", "username" => "account_finto" } } : {}) unless path.end_with?("/media")

      { "data" => [
        { "id" => "1790000041", "media_type" => "CAROUSEL_ALBUM", "timestamp" => "2026-12-10T09:00:00+0000",
          "caption" => "Alla scoperta del ghiaccio",
          "children" => { "data" => [
            { "id" => "1790004101", "media_type" => "IMAGE", "media_url" => "https://scontent.cdninstagram.com/a1.jpg" },
            { "id" => "1790004102", "media_type" => "VIDEO", "media_url" => "https://scontent.cdninstagram.com/a2.mp4",
              "thumbnail_url" => "https://scontent.cdninstagram.com/a2.jpg" } ] } },
        { "id" => "1790000042", "media_type" => "VIDEO", "timestamp" => "2026-11-02T09:00:00+0000", "caption" => "Il saggio",
          "media_url" => "https://scontent.cdninstagram.com/v.mp4", "thumbnail_url" => "https://scontent.cdninstagram.com/v.jpg" },
        { "id" => "1790000043", "media_type" => "IMAGE", "timestamp" => "2026-10-01T09:00:00+0000", "caption" => nil,
          "media_url" => "https://scontent.cdninstagram.com/f.jpg" },
        { "id" => "1790000044", "media_type" => "VIDEO", "timestamp" => "2026-09-01T09:00:00+0000", "caption" => "Senza file" }
      ] }
    end
  end

  setup do
    @client = FakeClient.new
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    @fetched = []
    FacebookMedia.fetcher = lambda do |uri, path, _max|
      @fetched << uri.to_s
      FileUtils.cp(file_fixture("sample.jpg"), path)
    end
  end

  teardown do
    FacebookMedia.fetcher = nil
    FileUtils.rm_rf(@outbox)
  end

  test "senza un Instagram collegato, usa l'account legato alla pagina Facebook e apre gli album" do
    media = InstagramMedia.for(organizations(:creola), client: @client)
    assert_equal [ "1234", { fields: "instagram_business_account{id,username}" } ], @client.calls.first
    listing = media.listing
    assert_match(/\A2 foto e 2 video dell'account Instagram @account_finto/, listing)
    assert_equal [ "foto 1790004101 | 10/12/2026 | - | Alla scoperta del ghiaccio (album, 1/2)",
                   "video 1790004102 | 10/12/2026 | - | Alla scoperta del ghiaccio (album, 2/2)",
                   "video 1790000042 | 02/11/2026 | - | Il saggio",
                   "foto 1790000043 | 01/10/2026 | - | (senza testo)" ], listing.lines.drop(1).map(&:strip)
    assert_equal "9001/media", @client.calls.second.first
  end

  test "scarica nella cartella di lavoro con il nome instagram-ID, solo dai server di Meta" do
    media = InstagramMedia.for(organizations(:creola), client: @client)
    assert_equal [ @outbox.join("instagram-1790000043.jpg").to_s ], media.download!(@outbox.to_s, [ "1790000043" ])
    assert_equal [ "https://scontent.cdninstagram.com/f.jpg" ], @fetched

    message = media.previews!(@outbox.to_s, %w[1790004102])
    assert_includes message, "_anteprime-instagram.jpg"
    assert_equal "https://scontent.cdninstagram.com/a2.jpg", @fetched.last, "per i video l'anteprima è la miniatura"

    error = assert_raises(FacebookMedia::Error) { media.download!(@outbox.to_s, [ "1790000044" ]) }
    assert_match "non è fra le foto e i video dell'account Instagram", error.message
  end

  test "se a Facebook non è legato nessun Instagram, o non c'è nessun collegamento, lo dice" do
    error = assert_raises(FacebookMedia::Error) { InstagramMedia.for(organizations(:creola), client: FakeClient.new(account: false)) }
    assert_match "non è collegato nessun account Instagram", error.message

    error = assert_raises(FacebookMedia::Error) { InstagramMedia.for(Organization.new(name: "Senza social"), client: @client) }
    assert_match "né un account Instagram né una pagina Facebook", error.message
  end
end
