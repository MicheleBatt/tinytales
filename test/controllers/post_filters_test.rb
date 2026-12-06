require "test_helper"

# I filtri dell'elenco dei post per origine (app o social) e per immagini e video allegati.
class PostFiltersTest < ActionDispatch::IntegrationTest
  setup do
    @org = organizations(:creola)
    @video = Rails.root.join("tmp/filtri-test-#{Process.pid}.mp4")
    system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=red:s=64x80:d=1", "-pix_fmt", "yuv420p", @video.to_s, exception: true)
    @con_foto = new_post("Con foto", media: { io: file_fixture("sample.jpg").open, filename: "foto.jpg", content_type: "image/jpeg" })
    @con_video = new_post("Con video", media: { io: @video.open, filename: "clip.mp4", content_type: "video/mp4" })
    @senza = new_post("Senza allegati")
    @importato = new_post("Importato da Facebook", origin: "facebook", user: nil)
  end

  teardown { FileUtils.rm_f(@video) }

  def new_post(title, media: nil, origin: "tinytales", user: users(:michele))
    post = @org.posts.new(title:, body: "Testo", origin:, user:, status: :draft)
    post.media = [ media ] if media
    post.save!
    post
  end

  def titles(q)
    get organization_posts_path(@org, vista: "lista", q:)
    css_select(".elenco-post h3").map { |h| h.text.strip }
  end

  test "origine: creati nell'app o pubblicati direttamente sui social" do
    assert_includes titles(origin_kind: "social"), "Importato da Facebook"
    assert_equal [ "Importato da Facebook" ], titles(origin_kind: "social")
    app = titles(origin_kind: "app")
    assert_includes app, "Con foto"
    assert_not_includes app, "Importato da Facebook"
    assert_select "select#q_origin_kind option[selected][value=app]"
  end

  test "immagini e video: con l'uno o l'altro, solo immagini, solo video, nessuno" do
    any = titles(with_media: "any")
    assert_includes any, "Con foto"
    assert_includes any, "Con video"
    assert_not_includes any, "Senza allegati"
    assert_equal true, titles(with_media: "image").include?("Con foto") && !titles(with_media: "image").include?("Con video")
    video = titles(with_media: "video")
    assert_includes video, "Con video"
    assert_not_includes video, "Con foto"
    none = titles(with_media: "none")
    assert_includes none, "Senza allegati"
    assert_not_includes none, "Con foto"
    assert_select "select#q_with_media option[selected][value=none]"
  end

  test "i due filtri insieme, e un valore sconosciuto si ignora" do
    assert_equal [ "Con video" ], titles(origin_kind: "app", with_media: "video")
    assert_includes titles(origin_kind: "boh", with_media: "boh"), "Importato da Facebook"
  end
end
