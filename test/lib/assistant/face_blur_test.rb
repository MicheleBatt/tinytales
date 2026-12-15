require "test_helper"

# L'oscuramento dei volti negli spezzoni video (Assistant::FaceBlur e lib/assistant/volti/oscura_volti.py).
class Assistant::FaceBlurTest < ActiveSupport::TestCase
  setup do
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    @clip = SampleVideos.make(@outbox.join("coro.mp4"), kbps: 1000).to_s
  end

  teardown { FileUtils.rm_rf(@outbox) }

  def recipe(data)
    @outbox.join("_oscura.json").tap { |path| path.write(JSON.generate(data)) }.to_s
  end

  def refused(data, message)
    error = assert_raises(Assistant::Video::Error) { Assistant::FaceBlur.new(recipe(data)) }
    assert_match message, error.message
  end

  test "ricetta: uscita semplice, video da cartelle ammesse, zone in frazioni del fotogramma e tempi dentro lo spezzone" do
    base = { "video" => @clip, "uscita" => "coro-oscurato.mp4" }
    assert Assistant::FaceBlur.new(recipe(base.merge("escludi" => [ { "x" => 0.1, "y" => 0, "larghezza" => 0.2, "altezza" => 0.3 } ])))
    refused(base.merge("uscita" => "../fuori.mp4"), "«uscita»")
    refused(base.merge("video" => "/etc/passwd"), /solo file del contesto|formato non ammesso/)
    refused(base.merge("durata" => 1000), "«durata»")
    refused(base.merge("escludi" => [ { "x" => 1.5, "y" => 0, "larghezza" => 0.2, "altezza" => 0.3 } ]), "«x»")
    refused(base.merge("aggiungi" => [ { "x" => 0.1, "y" => 0.1, "larghezza" => 0.1, "altezza" => 0.1, "da" => 1, "a" => 5 } ]), "«a»")
    refused(base.merge("aggiungi" => "tutto"), "una lista")
  end

  test "oscura davvero: l'ovale aggiunto a mano si sfoca, il resto del fotogramma no, e l'audio resta" do
    skip "manca .venv (bin/setup)" unless File.executable?(Assistant::FaceBlur.python)

    blur = Assistant::FaceBlur.new(recipe({ "video" => @clip, "uscita" => "coro-oscurato.mp4",
                                            "aggiungi" => [ { "x" => 0.3, "y" => 0.3, "larghezza" => 0.4, "altezza" => 0.2 } ] }))
    out = blur.render!
    assert_equal @outbox.join("coro-oscurato.mp4").to_s, out
    assert_empty @outbox.glob("_oscuramento-*"), "il file provvisorio non resta"
    assert_equal 0, blur.report["max_faces"], "nel video di prova non ci sono volti"
    assert_match "audio originale", blur.summary
    assert Assistant::Video.audio?(out)

    before, after = [ @clip, out ].map { |path| frame_pixels(path) }
    center = ->(img) { img[860..1060].map { |row| row[400..680] }.flatten }
    corner = ->(img) { img[100..200].map { |row| row[50..150] }.flatten }
    assert_operator difference(center.(before), center.(after)), :>, 8, "dentro l'ovale l'immagine cambia (sfocata)"
    assert_operator difference(corner.(before), corner.(after)), :<, 3, "fuori dall'ovale resta com'era"
  end

  # Il primo fotogramma in scala di grigi, 1080×1920, come righe di numeri.
  def frame_pixels(path)
    raw = IO.popen([ "ffmpeg", "-v", "error", "-i", path, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "gray", "-" ], &:read)
    raw.bytes.each_slice(1080).to_a
  end

  def difference(a, b) = a.zip(b).sum { |x, y| (x - y).abs } / a.size.to_f
end
