require "test_helper"

# bin/assistant grafica: una pagina HTML e CSS di Claude diventa un'immagine, fotografata da Chrome
# con i soli file ammessi e senza internet.
class Assistant::GraphicTest < ActiveSupport::TestCase
  RESOURCES = Rails.root.join("lib/assistant/risorse")
  LOGO = RESOURCES.join("logo_trasparente.png").to_s

  setup do
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
  end

  teardown { FileUtils.rm_rf(@outbox) }

  def page(body, style: "body { width: 1080px; height: 1350px; background: #2b3a2a; }", name: "_grafica.html")
    @outbox.join(name).tap do |path|
      path.write(<<~HTML)
        <!doctype html><html><head><meta charset="utf-8">
        <link rel="stylesheet" href="#{RESOURCES.join('grafica.css')}"><style>#{style}</style></head>
        <body>#{body}</body></html>
      HTML
    end.to_s
  end

  test "fotografa la pagina alla misura del formato, con caratteri e immagini ammessi, e prepara la miniatura" do
    graphic = Assistant::Graphic.new(page(%(<h1 style="font: italic 400 160px 'Playfair Display'; color: #fff">Prova</h1>
                                           <img src="#{LOGO}" style="width: 300px">)), "prova.jpg").render!

    assert_equal "1080x1350", `identify -format %wx%h #{graphic.output}`
    assert_equal "300x375", `identify -format %wx%h #{@outbox.join('_miniatura-prova.png')}`
    assert_empty graphic.refused
    assert_match "Grafica salvata in #{@outbox.join('prova.jpg')} (1080×1350)", graphic.summary
    # Il logo c'è: la zona dell'immagine non è tutta del colore di fondo.
    assert_operator `convert #{graphic.output} -crop 300x300+8+200 -format "%[fx:standard_deviation]" info:`.to_f, :>, 0.05
  end

  test "i livelli dei video: verticali e con lo sfondo trasparente" do
    html = page(%(<h1 style="font: 700 120px 'Playfair Display'; color: #fff">Titolo</h1>),
                style: "html, body { background: transparent; } body { width: 1080px; height: 1920px; }")
    graphic = Assistant::Graphic.new(html, "_titolo.png", "verticale", transparent: true).render!

    assert_equal "1080x1920 0", `convert #{graphic.output} -format "%wx%h %[fx:minima.a]" info:`
  end

  test "ogni carattere del foglio di stile esiste, e i nuovi si usano con il loro nome" do
    css = RESOURCES.join("grafica.css").read
    css.scan(/url\("([^"]+)"\)/).flatten.each { |file| assert RESOURCES.join(file).file?, "manca #{file}" }
    [ "Bodoni Moda", "Cormorant Garamond", "DM Serif Display", "Manrope", "Libre Franklin" ].each do |family|
      assert_includes css, %(font-family: "#{family}")
    end
    graphic = Assistant::Graphic.new(page(%(<h1 style="font: 600 160px 'Bodoni Moda'; color: #fff">Bodoni</h1>
                                           <p style="font: 400 60px 'Libre Franklin'; color: #fff">Franklin</p>)), "caratteri.png").render!
    assert_empty graphic.refused, "i caratteri variabili si caricano dalle risorse"
  end

  test "funziona anche con le regole di ImageMagick delle chat, che vietano /tmp" do
    graphic = with_chat_imagemagick_rules(@outbox) do
      Assistant::Graphic.new(page(%(<h1 style="color: #fff">Chat</h1>)), "chat.jpg").render!
    end

    assert_equal "1080x1350", `identify -format %wx%h #{graphic.output}`
    assert_equal %w[_grafica.html _miniatura-chat.png chat.jpg], @outbox.children.map { |path| path.basename.to_s }.sort,
                 "la cartella temporanea non resta"
  end

  test "solo i file ammessi: niente segreti, niente file fuori dalle cartelle, niente file:// e niente internet" do
    secret = Rails.root.join("config/master.key")
    outside = Rails.root.join("Gemfile")
    html = page(<<~HTML)
      <img src="#{secret}"><img src="#{outside}"><img src="file:///etc/hostname">
      <img src="https://upload.wikimedia.org/wikipedia/commons/a/a9/Example.jpg">
      <img src="#{@outbox}/../../../config/database.yml">
    HTML
    graphic = Assistant::Graphic.new(html, "prova.png").render!

    assert_includes graphic.refused, secret.to_s
    assert_includes graphic.refused, outside.to_s
    assert graphic.refused.none? { |path| path.include?("hostname") || path.include?("wikimedia") }, "non arrivano nemmeno al server"
    assert_match "non li ha potuti usare", graphic.summary

    assert_nil graphic.allowed_file("/etc/passwd")
    assert_nil graphic.allowed_file(secret.to_s)
    assert_nil graphic.allowed_file("#{@outbox}/../../../config/database.yml")
    assert_nil graphic.allowed_file(Rails.root.join("public/404.html").to_s), "una pagina HTML solo dalla cartella di lavoro"
    assert_equal LOGO, graphic.allowed_file(LOGO)
    assert_equal RESOURCES.join("font/Cinzel-500.ttf").to_s, graphic.allowed_file(RESOURCES.join("font/Cinzel-500.ttf").to_s)
  end

  test "pagina nella cartella di lavoro, nome, formato e trasparenza controllati" do
    html = page("<p>x</p>")
    { [ "/etc/hosts", "a.jpg" ] => "cartella di lavoro",
      [ html, "../fuori.jpg" ] => "Nome del file",
      [ html, "a.gif" ] => "Nome del file",
      [ html, "a.jpg", "panoramico" ] => "Formato sconosciuto" }.each do |args, message|
      error = assert_raises(Assistant::Graphic::Error, Assistant::Video::Error) { Assistant::Graphic.new(*args) }
      assert_match message, error.message
    end
    error = assert_raises(Assistant::Graphic::Error) { Assistant::Graphic.new(html, "a.jpg", transparent: true) }
    assert_match "solo con un file .png", error.message
    @outbox.join("_nota.txt").write("x")
    error = assert_raises(Assistant::Graphic::Error) { Assistant::Graphic.new(@outbox.join("_nota.txt").to_s, "a.jpg") }
    assert_match ".html", error.message
  end
end
