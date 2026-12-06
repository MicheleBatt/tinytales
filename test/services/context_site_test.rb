require "test_helper"

# Foto e video del sito di contesto, scaricati dall'app al posto di Claude. Niente rete: risposte finte.
class ContextSiteTest < ActiveSupport::TestCase
  PAGE = <<~HTML
    <html><head><title> Festa   d'autunno </title>
      <meta property="og:image" content="https://www.sanmichele.it/img/copertina.jpg">
    </head><body>
      <img src="/img/castagne.jpg" alt="Castagne in cortile">
      <img srcset="/img/coro-480.jpg 480w, /img/coro-1080.jpg 1080w" src="/img/coro-480.jpg" alt="Il coro">
      <img src="https://cdn.esterno.net/foto/gita.webp">
      <img src="/img/icona.svg"> <img src="data:image/png;base64,AAAA">
      <video poster="/img/saggio-copertina.jpg"><source src="/video/saggio.mp4"></video>
      <a href="/eventi/natale.html#programma">Natale</a> <a href="https://sanmichele.it/chi-siamo">Chi siamo</a>
      <a href="https://altro-sito.it/pagina">Altro sito</a> <a href="/galleria/grande.jpg">Foto grande</a>
      <a href="mailto:info@sanmichele.it">Scrivici</a>
    </body></html>
  HTML

  setup do
    @organization = organizations(:san_michele)
    @organization.update_column(:context_urls, [ "https://www.sanmichele.it/eventi/autunno.html" ])
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
    @requests = []
    @responses = {}
    @addresses = Hash.new([ "93.184.216.34" ])
    ContextSite.resolver = ->(host) { @addresses[host] }
    ContextSite.requester = lambda do |uri, ip, max_size, path|
      @requests << [ uri.to_s, ip ]
      code, body, location = @responses.fetch(uri.to_s) { [ 200, file_fixture("sample.jpg").binread ] }
      File.binwrite(path, body.to_s.first(max_size + 1)) if code == 200
      raise ContextSite::Error, "Il file supera il limite" if body.to_s.bytesize > max_size

      ContextSite::Response.new(code:, location:, content_type: nil)
    end
    @responses["https://www.sanmichele.it/eventi/autunno.html"] = [ 200, PAGE ]
    @rendered = {}
    ContextSite.renderer = ->(url, hosts) { @rendered[url] }
    @site = ContextSite.new(@organization)
  end

  teardown do
    ContextSite.requester = nil
    ContextSite.renderer = ->(url, hosts) { ContextSite.chrome_render(url, hosts) }
    ContextSite.resolver = ->(host) { Resolv.getaddresses(host) }
    FileUtils.rm_rf(@outbox)
  end

  test "serve un sito come contesto" do
    @organization.update_column(:context_urls, [])
    assert_raises(ContextSite::Error) { ContextSite.new(@organization) }
  end

  test "una pagina: titolo, foto e video numerati (la versione più grande), pagine collegate dello stesso sito" do
    page = @site.page("https://www.sanmichele.it/eventi/autunno.html")
    assert_equal "Festa d'autunno", page.title
    assert_equal [ [ 1, "foto", "https://www.sanmichele.it/img/copertina.jpg" ],
                   [ 2, "foto", "https://www.sanmichele.it/img/castagne.jpg" ],
                   [ 3, "foto", "https://www.sanmichele.it/img/coro-1080.jpg" ],
                   [ 4, "foto", "https://cdn.esterno.net/foto/gita.webp" ],
                   [ 5, "video", "https://www.sanmichele.it/video/saggio.mp4" ],
                   [ 6, "foto", "https://www.sanmichele.it/galleria/grande.jpg" ] ],
                 page.media.map { |m| [ m.number, m.kind, m.url ] }
    assert_equal "Castagne in cortile", page.media.second.description
    assert_equal "https://www.sanmichele.it/img/saggio-copertina.jpg", page.media.fifth.preview
    assert_equal [ "https://www.sanmichele.it/eventi/natale.html", "https://sanmichele.it/chi-siamo" ], page.links

    listing = @site.listing("https://www.sanmichele.it/eventi/autunno.html")
    assert_includes listing, "2. foto · https://www.sanmichele.it/img/castagne.jpg · «Castagne in cortile»"
    assert_includes listing, "Pagine collegate dello stesso sito (2):"
  end

  test "un sito fatto con JavaScript: vale la pagina aperta dal browser, con sfondi, link e testo" do
    @responses["https://www.sanmichele.it/progetto"] = [ 200, "<html><head><title>App</title></head><body><div id=root></div></body></html>" ]
    @rendered["https://www.sanmichele.it/progetto"] = <<~HTML
      <html><head><title>Progetto educativo</title><style>.x{}</style></head><body>
        <nav><a href="/chi-siamo">Chi siamo</a> <a href="/blog">Blog</a></nav>
        <img src="/assets/hero.jpg" alt="Scena educativa">
        <section style="background-image: url(&quot;/assets/vita-alla-schola.jpg&quot;)"><h2>Vita alla Schola</h2></section>
        <div style="background: url('/assets/cubi.jpg') center"></div>
        <h1>Il nostro progetto</h1><p>Accompagnare prima che correggere.</p>
        <script>var segreto = 1;</script><div hidden>nascosto</div>
      </body></html>
    HTML
    page = @site.page("https://www.sanmichele.it/progetto")
    assert_equal "Progetto educativo", page.title
    assert_equal %w[https://www.sanmichele.it/assets/hero.jpg https://www.sanmichele.it/assets/vita-alla-schola.jpg
                    https://www.sanmichele.it/assets/cubi.jpg], page.media.map(&:url)
    assert_equal "Vita alla Schola", page.media.second.description
    assert_equal %w[https://www.sanmichele.it/chi-siamo https://www.sanmichele.it/blog], page.links
    assert_includes page.text, "Il nostro progetto\nAccompagnare prima che correggere."
    assert_not_includes page.text, "segreto"
    assert_not_includes page.text, "nascosto"
    assert_includes @site.listing("https://www.sanmichele.it/progetto"), "Testo della pagina, come lo vede un visitatore:"

    # senza Chrome (o se non risponde) vale l'HTML arrivato dal server
    assert_equal "Festa d'autunno", @site.page("https://www.sanmichele.it/eventi/autunno.html").title
  end

  test "Chrome può collegarsi solo al sito di contesto: niente altri siti, rete locale o questo computer" do
    cmd = ContextSite.chrome_command("https://www.sanmichele.it/", @organization.context_hosts, "/tmp/profilo")
    assert_includes cmd, "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE sanmichele.it, EXCLUDE www.sanmichele.it"
    assert_includes cmd, "--proxy-server=http://127.0.0.1:9"
    assert_includes cmd, "--proxy-bypass-list=sanmichele.it;www.sanmichele.it;<-loopback>"
    assert_includes cmd, "--blink-settings=imagesEnabled=false"
    assert_includes cmd, "--dump-dom"
    assert_equal "https://www.sanmichele.it/", cmd.last
  end

  test "l'aspetto di una pagina: due fotografie, i colori che si vedono, caratteri e colori dello stile" do
    skip "ImageMagick non installato" unless system("which convert > /dev/null 2>&1")

    shots = []
    ContextSite.screenshotter = lambda do |url, hosts, path, size|
      shots << [ url, hosts, size ]
      system("convert", "-size", "200x100", "xc:#7A2E3A", "-fill", "#EAE3D9", "-draw", "rectangle 0,0 199,24", path)
    end
    @responses["https://www.sanmichele.it/progetto"] = [ 200, "<html></html>" ]
    @rendered["https://www.sanmichele.it/progetto"] = <<~HTML
      <html><head><title>Progetto</title>
        <link href="https://fonts.googleapis.com/css2?family=Cinzel:wght@400;700&family=Playfair+Display&display=swap" rel="stylesheet">
        <link rel="stylesheet" href="/assets/stile.css"><link rel="stylesheet" href="https://altro-sito.it/x.css">
        <style>:root { --primary: 345 45% 33%; } h1 { font-family: "Playfair Display", serif; color: #7a2e3a; }</style>
      </head><body><h1 style="color: rgb(122, 46, 58)">Ciao</h1></body></html>
    HTML
    @responses["https://www.sanmichele.it/assets/stile.css"] = [ 200, "body { font-family: 'Source Sans 3', sans-serif; background: #FFF; } a { color: #7A2E3A }" ]

    result = @site.appearance!(@outbox.to_s, "https://www.sanmichele.it/progetto")
    assert_equal [ [ "https://www.sanmichele.it/progetto", @organization.context_hosts, "1440,2000" ],
                   [ "https://www.sanmichele.it/progetto", @organization.context_hosts, "390,1700" ] ], shots
    assert_includes result, "- computer (1440×2000): #{@outbox.join('_aspetto-progetto-computer.png')}"
    assert_includes result, "- telefono (390×1700): #{@outbox.join('_aspetto-progetto-telefono.png')}"
    assert_match(/Colori dominanti nella fotografia.*\n- #7\h{5} \(7\d%\)\n- #E\h{5} \(2\d%\)/m, result)
    assert_includes result, "- Cinzel (Google Fonts) (1)"
    assert_includes result, "- Playfair Display (Google Fonts) (1)"
    assert_includes result, "- Source Sans 3 (1)"
    assert_includes result, "- #7A2E3A (3)", "esadecimale e rgb() contano lo stesso colore"
    assert_includes result, "- #7A2E41 (1)", "la variabile HSL alla Tailwind diventa esadecimale"
    assert_not @requests.any? { |url, _| url.include?("altro-sito") }, "i fogli di stile di altri siti non si scaricano"
  ensure
    ContextSite.screenshotter = ->(url, hosts, path, size) { ContextSite.chrome_screenshot(url, hosts, path, size) }
  end

  test "per fotografare, Chrome carica immagini e caratteri di Google Fonts, ma resta chiuso a tutto il resto" do
    cmd = ContextSite.chrome_command("https://www.sanmichele.it/", @organization.context_hosts, "/tmp/p",
                                     screenshot: "/tmp/x.png", size: "390,1700")
    assert_includes cmd, "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE sanmichele.it, EXCLUDE www.sanmichele.it, " \
                         "EXCLUDE fonts.googleapis.com, EXCLUDE fonts.gstatic.com"
    assert_includes cmd, "--proxy-bypass-list=sanmichele.it;www.sanmichele.it;fonts.googleapis.com;fonts.gstatic.com;<-loopback>"
    assert_includes cmd, "--screenshot=/tmp/x.png"
    assert_includes cmd, "--window-size=390,1700"
    assert_not_includes cmd, "--blink-settings=imagesEnabled=false"
    assert_not_includes cmd, "--dump-dom"
  end

  test "si leggono solo le pagine del sito di contesto, anche dopo i rimandi" do
    error = assert_raises(ContextSite::Error) { @site.page("https://altro-sito.it/pagina") }
    assert_match "solo le pagine del sito di contesto", error.message
    assert_raises(ContextSite::Error) { @site.page("file:///etc/passwd") }
    assert_raises(ContextSite::Error) { @site.page("https://utente:pw@www.sanmichele.it/") }

    @responses["https://sanmichele.it/vecchia"] = [ 301, nil, "https://altro-sito.it/trappola" ]
    assert_raises(ContextSite::Error) { @site.page("https://sanmichele.it/vecchia") }
    assert_not @requests.any? { |url, _| url.include?("altro-sito") }, "il rimando fuori dal sito non viene seguito"

    @responses["https://sanmichele.it/spostata"] = [ 302, nil, "/eventi/autunno.html" ]
    @responses["https://sanmichele.it/eventi/autunno.html"] = [ 200, PAGE ]
    assert_equal "Festa d'autunno", @site.page("https://sanmichele.it/spostata").title
  end

  test "niente indirizzi della rete locale o di questo computer, nemmeno per i file" do
    @addresses["www.sanmichele.it"] = [ "127.0.0.1" ]
    error = assert_raises(ContextSite::Error) { ContextSite.new(@organization).page("https://www.sanmichele.it/eventi/autunno.html") }
    assert_match "non è un indirizzo pubblico", error.message

    @addresses["www.sanmichele.it"] = [ "93.184.216.34" ]
    %w[10.0.0.5 192.168.1.10 169.254.169.254 ::1 fd00::1 0.0.0.0].each do |address|
      @addresses["cdn.esterno.net"] = [ address ]
      assert_raises(ContextSite::Error, address) { ContextSite.new(@organization).download!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", [ "4" ]) }
    end
    assert @requests.all? { |_, ip| ip == "93.184.216.34" }, "la richiesta va all'indirizzo controllato"
  end

  test "scarica nella cartella di lavoro solo i numeri della pagina, riconoscendo il tipo dal contenuto" do
    saved = @site.download!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", %w[2 4])
    assert_equal [ @outbox.join("sito-2-castagne.jpg").to_s, @outbox.join("sito-4-gita.jpg").to_s ], saved
    assert saved.all? { |path| File.file?(path) }
    assert_empty @outbox.glob("_scarico-*")

    @responses["https://www.sanmichele.it/img/copertina.jpg"] = [ 200, "<html>non è una foto</html>" ]
    error = assert_raises(ContextSite::Error) { @site.download!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", [ "1" ]) }
    assert_match "non è una foto o un video", error.message
    assert_empty @outbox.glob("sito-1-*")

    assert_raises(ContextSite::Error) { @site.download!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", [ "99" ]) }
    assert_raises(ContextSite::Error) { @site.download!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", (1..11).map(&:to_s)) }
    assert_raises(ContextSite::Error) { @site.download!(Rails.root.join("public").to_s, "https://www.sanmichele.it/eventi/autunno.html", [ "2" ]) }
  end

  test "le anteprime: un foglio con le foto scelte, per un video la sua copertina" do
    skip "ImageMagick non installato" unless system("which montage > /dev/null 2>&1")

    result = @site.previews!(@outbox.to_s, "https://www.sanmichele.it/eventi/autunno.html", %w[2 5])
    assert_includes result, @outbox.join("_anteprime-sito.jpg").to_s
    assert @outbox.join("_anteprime-sito.jpg").file?
    assert_includes @requests.map(&:first), "https://www.sanmichele.it/img/saggio-copertina.jpg"
    assert_empty @outbox.glob("_anteprima-sito-*"), "le singole anteprime non restano"
  end
end
