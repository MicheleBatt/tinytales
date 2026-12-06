require "test_helper"

class VisualGalleryTest < ActiveSupport::TestCase
  setup do
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    @gallery = VisualGallery.new(organizations(:creola))
  end

  teardown { FileUtils.rm_rf(@outbox) }

  def attach(post, filename, content_type, io: file_fixture("sample.jpg").open)
    post.media.attach(io:, filename:, content_type:, identify: false)
  end

  test "un foglio con immagini e copertine dei video dei post più recenti, con l'idea grafica dalle note" do
    video = @outbox.join("_clip.mp4")
    system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=orange:s=320x400:d=2", "-pix_fmt", "yuv420p", video.to_s,
           exception: true)
    attach(posts(:mensa), "mensa.jpg", "image/jpeg")
    posts(:mensa).update!(notes: "Foto da confermare.\nIdea grafica: menù scritto a gessetto su lavagna, logo in alto a destra")
    posts(:open_day).update!(notes: "Linguaggio video: mosaico che si compone — perché: tante attività diverse")
    attach(posts(:open_day), "open-day.mp4", "video/mp4", io: video.open)
    attach(posts(:recita_san_michele), "recita.jpg", "image/jpeg")

    message = with_chat_imagemagick_rules(@outbox) { @gallery.sheet!(@outbox.to_s) } # come nelle chat: niente /tmp

    assert_includes message, "#{@outbox.join('_galleria.jpg')} (guardala con Read)"
    lines = message.lines.grep(/\A\d+\. /)
    assert_equal 2, lines.size, "solo i post dell'organizzazione"
    assert_match(/\A1\. post #{posts(:open_day).id} · .* · video \(4 fotogrammi\) «open-day.mp4» · linguaggio: mosaico che si compone — perché: tante attività diverse\n\z/,
                 lines[0], "dal più recente, con il linguaggio del video")
    assert_includes lines[1], "immagine «mensa.jpg» · idea: menù scritto a gessetto su lavagna, logo in alto a destra"
    assert File.size(@outbox.join("_galleria.jpg")).positive?
    assert_equal %w[_clip.mp4 _galleria.jpg], @outbox.children.map { |path| path.basename.to_s }.sort, "nessun file temporaneo resta"
  end

  test "senza grafiche lo dice, e si salva solo nella cartella di lavoro" do
    assert_match "hai campo libero", @gallery.sheet!(@outbox.to_s)
    [ Rails.root.join("tmp").to_s, "/nessuna/cartella" ].each do |dir|
      error = assert_raises(VisualGallery::Error) { @gallery.sheet!(dir) }
      assert_no_match(/scarica/i, error.message)
    end
  end
end
