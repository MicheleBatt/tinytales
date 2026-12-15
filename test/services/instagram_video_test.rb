require "test_helper"

# La copia leggera dei video per Instagram: fatta solo se serve, con colori standard e pochi dati al secondo,
# senza toccare l'originale.
class InstagramVideoTest < ActiveSupport::TestCase
  setup { @dir = Pathname(Dir.mktmpdir("instagram-video-test-")) }
  teardown { FileUtils.rm_rf(@dir) }

  test "un video pesante a gamma piena diventa una copia leggera e standard; l'originale resta com'è" do
    source = SampleVideos.make(@dir.join("pesante.mp4"), heavy: true)
    before = File.binread(source)
    assert_operator InstagramVideo.probe(source)[:kbps], :>, InstagramVideo::LIGHT_KBPS

    target = InstagramVideo.prepare!(source, @dir.join("copia.mp4"))
    info = InstagramVideo.probe(target)
    assert_equal [ "h264", "yuv420p", 1080, 1920 ], info.values_at(:codec, :pix_fmt, :width, :height)
    assert_operator info[:kbps], :<=, InstagramVideo::LIGHT_KBPS
    assert InstagramVideo.light?(info)
    assert_equal before, File.binread(source)
  end

  test "un video già leggero si carica com'è: nessuna copia" do
    source = SampleVideos.make(@dir.join("leggero.mp4"), heavy: false)
    assert_nil InstagramVideo.prepare!(source, @dir.join("copia.mp4"))
    assert_not @dir.join("copia.mp4").exist?
  end

  test "un file che non è un video dà un errore chiaro" do
    error = assert_raises(InstagramVideo::Error) { InstagramVideo.prepare!(file_fixture("sample.jpg"), @dir.join("copia.mp4")) }
    assert_match(/non si legge|non contiene video/, error.message)
  end

  test "per Instagram che scarica dal deposito va l'originale, anche ricco; la copia solo fuori dalle specifiche dei reel" do
    rich = SampleVideos.make(@dir.join("ricco.mp4"), kbps: 8000)
    assert_operator InstagramVideo.probe(rich)[:kbps], :>, InstagramVideo::LIGHT_KBPS
    assert_nil InstagramVideo.prepare!(rich, @dir.join("copia.mp4"), mode: :download), "8 Mbit/s vanno bene a Instagram"
    assert InstagramVideo.prepare!(rich, @dir.join("leggera.mp4"), mode: :light), "per il caricamento diretto no"

    heavy = SampleVideos.make(@dir.join("pesante.mp4"), heavy: true)
    target = InstagramVideo.prepare!(heavy, @dir.join("copia.mp4"), mode: :download)
    info = InstagramVideo.probe(target)
    assert_equal [ "h264", "yuv420p", 1080, "aac" ], info.values_at(:codec, :pix_fmt, :width, :audio)
    assert InstagramVideo.downloadable?(info)
  end

  test "un video lungo che supererebbe i 300 MB di Instagram va in una copia che ci sta" do
    info = { codec: "h264", pix_fmt: "yuv420p", audio: "aac", width: 1080, kbps: 9000, seconds: 600, bytes: 650 * 1024 * 1024 }
    assert_not InstagramVideo.downloadable?(info)
    assert_operator InstagramVideo.download_kbps(info) * 600 / 8 / 1024, :<, 290, "la copia sta sotto il limite"
    assert_equal InstagramVideo::DOWNLOAD_COPY_KBPS, InstagramVideo.download_kbps(info.merge(seconds: 60))
    assert InstagramVideo.downloadable?(info.merge(seconds: 60, bytes: 70 * 1024 * 1024))
  end
end
