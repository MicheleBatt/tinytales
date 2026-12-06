require "net/http"
require "resolv"
require "ipaddr"
require "open3"

# Le foto e i video dei siti di contesto di un'organizzazione, per Claude (bin/assistant sito):
# l'elenco di una pagina, un foglio di anteprime numerate e lo scaricamento nella cartella di lavoro della chat.
#
# Claude può leggere il sito con WebFetch, ma non scaricarne i file. Lo fa l'app, con regole sue:
# - molti siti costruiscono la pagina con JavaScript (l'HTML che arriva dal server è quasi vuoto): la pagina
#   la apre Google Chrome senza finestra, come un visitatore, ma può collegarsi solo al sito di quella pagina
#   (niente altri siti, niente rete locale) e senza scaricare immagini; senza Chrome, vale l'HTML così com'è;
# - le pagine devono essere di uno dei siti di contesto (stesso nome, con o senza «www.»), anche dopo i rimandi;
# - Claude indica una pagina e dei numeri: i file sono solo quelli che l'app trova in quella pagina,
#   che rilegge ogni volta (anche se stanno su un altro server, come le immagini su un servizio esterno);
# - solo indirizzi pubblici: niente computer della rete locale né questo stesso computer;
# - solo immagini e video, riconosciuti dal contenuto del file, entro un limite di dimensione;
# - si scrive solo nella cartella di lavoro di una chat (o di una richiesta di proposte, o di un'analisi).
#
# Per l'analisi del contesto c'è anche l'aspetto di una pagina: due fotografie (schermo grande e telefono),
# fatte da Chrome con le stesse regole (in più, i caratteri di Google Fonts, perché la pagina si veda com'è),
# e i caratteri e i colori più usati nel suo stile.
class ContextSite
  class Error < StandardError; end

  MAX_PAGE_SIZE = 5.megabytes
  MAX_MEDIA = 80
  MAX_LINKS = 80
  MAX_DOWNLOADS = 10
  MAX_PREVIEWS = 12
  MAX_IMAGE_SIZE = 30.megabytes
  MAX_VIDEO_SIZE = 300.megabytes
  MAX_REDIRECTS = 3
  EXTENSIONS = { "image/jpeg" => ".jpg", "image/png" => ".png", "image/webp" => ".webp", "image/gif" => ".gif",
                 "video/mp4" => ".mp4", "video/quicktime" => ".mov", "video/webm" => ".webm" }.freeze
  # Estensioni che di sicuro non sono foto o video utilizzabili: non si elencano.
  SKIPPED = /\.(svg|ico|css|js|pdf|zip)\z/i
  VIDEO = /\.(mp4|mov|m4v|webm)\z/i
  IMAGE = /\.(jpe?g|png|webp|gif)\z/i
  FONT = Rails.root.join("lib/assistant/risorse/font/Nunito-800.ttf").to_s
  CHROME = ENV.fetch("CHROME_BIN", "google-chrome")
  RENDER_TIMEOUT = 30
  MAX_TEXT = 8_000
  # Per le fotografie: i caratteri della pagina vengono quasi sempre da qui.
  FONT_HOSTS = %w[fonts.googleapis.com fonts.gstatic.com].freeze
  SCREENS = { "computer" => "1440,2000", "telefono" => "390,1700" }.freeze
  MAX_STYLESHEETS = 4
  MAX_STYLESHEET_SIZE = 2.megabytes

  Media = Data.define(:number, :kind, :url, :description, :preview) do
    def video? = kind == "video"
  end
  Page = Data.define(:url, :title, :media, :links, :text)
  # Una risposta HTTP: il corpo, se c'è, è già nel file indicato.
  Response = Data.define(:code, :location, :content_type)

  # Nei test si sostituiscono: chi fa la richiesta (uri, indirizzo IP, limite, file) → Response,
  # e chi risolve i nomi (nome → indirizzi IP).
  cattr_accessor :requester
  cattr_accessor :resolver, default: ->(host) { Resolv.getaddresses(host) }
  # Chi apre la pagina come un browser (indirizzo, nomi del suo sito) → HTML dopo il JavaScript, oppure nil.
  cattr_accessor :renderer, default: ->(url, hosts) { ContextSite.chrome_render(url, hosts) }
  # Chi fotografa la pagina (indirizzo, nomi del sito, file, «larghezza,altezza») → true se il file c'è.
  cattr_accessor :screenshotter, default: ->(url, hosts, path, size) { ContextSite.chrome_screenshot(url, hosts, path, size) }

  # Il comando di Chrome: può collegarsi solo al sito della pagina. Gli altri nomi non si risolvono, e tutto
  # il resto (anche gli indirizzi IP scritti per esteso, compreso questo computer) passa da un proxy che non esiste.
  # Per leggere la pagina, senza immagini; per fotografarla, con le immagini e i caratteri di Google Fonts.
  def self.chrome_command(url, hosts, profile, screenshot: nil, size: nil)
    allowed = screenshot ? hosts + FONT_HOSTS : hosts
    cmd = [ CHROME, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check", "--disable-extensions",
            "--disable-background-networking", "--disable-sync", "--mute-audio", "--user-data-dir=#{profile}",
            "--host-resolver-rules=MAP * ~NOTFOUND, #{allowed.map { |host| "EXCLUDE #{host}" }.join(', ')}",
            "--proxy-server=http://127.0.0.1:9", "--proxy-bypass-list=#{allowed.join(';')};<-loopback>",
            "--virtual-time-budget=10000" ]
    cmd += if screenshot
      [ "--hide-scrollbars", "--window-size=#{size}", "--screenshot=#{screenshot}" ]
    else
      [ "--blink-settings=imagesEnabled=false", "--dump-dom" ]
    end
    cmd << url.to_s
  end

  def self.chrome_render(url, hosts)
    run_chrome { |profile| chrome_command(url, hosts, profile) }
  end

  def self.chrome_screenshot(url, hosts, path, size)
    run_chrome { |profile| chrome_command(url, hosts, profile, screenshot: path, size:) }
    File.size?(path).to_i.positive?
  end

  # Lancia Chrome con un profilo nuovo, che poi si cancella; restituisce quello che scrive, o nil se non risponde.
  def self.run_chrome
    Dir.mktmpdir("chrome-", Rails.root.join("tmp")) do |profile|
      Open3.popen3(*yield(profile), pgroup: true) do |stdin, stdout, stderr, wait|
        stdin.close
        output = Thread.new { stdout.read(MAX_PAGE_SIZE) }
        errors = Thread.new { stderr.read }
        unless wait.join(RENDER_TIMEOUT)
          Process.kill("KILL", -wait.pid)
          return nil
        end
        errors.join(5)
        output.value.to_s.presence
      end
    end
  rescue Errno::ENOENT, Errno::ESRCH
    nil
  end

  def initialize(organization)
    @organization = organization
    @hosts = organization.context_hosts
    raise Error, "Nel contesto di «#{organization.name}» non c'è nessun sito web." if @hosts.empty?

    @pages = {}
  end

  # Una pagina del sito: titolo, foto e video numerati, pagine collegate dello stesso sito.
  def page(url)
    uri = site_uri!(url)
    @pages[uri.to_s] ||= begin
      html, final = fetch_page(uri)
      (@documents ||= {})[final.to_s] = html
      parse(html, final)
    end
  end

  def listing(url)
    page = page(url)
    media = page.media.map do |m|
      "#{m.number}. #{m.kind} · #{m.url}#{" · «#{m.description.truncate(100)}»" if m.description.present?}"
    end
    <<~TXT.strip
      Pagina: #{page.url}
      Titolo: #{page.title.presence || '(senza titolo)'}

      Foto e video (#{page.media.size}#{', i primi' if page.media.size == MAX_MEDIA}):
      #{media.join("\n").presence || '(nessuno)'}

      Pagine collegate dello stesso sito (#{page.links.size}):
      #{page.links.join("\n").presence || '(nessuna)'}

      Testo della pagina, come lo vede un visitatore#{' (solo l\'inizio)' if page.text.size >= MAX_TEXT}:
      #{page.text.presence || '(nessun testo)'}
    TXT
  end

  # L'aspetto di una pagina, per l'analisi del contesto: due fotografie nella cartella di lavoro (file «_aspetto-…»,
  # da guardare con Read), più i caratteri e i colori che il suo stile usa di più.
  def appearance!(dir, url)
    outbox = outbox!(dir)
    page = page(url)
    name = URI(page.url).path.split("/").last.to_s.parameterize.first(40).presence || "home"
    paths = SCREENS.to_h do |screen, size|
      path = File.join(outbox, "_aspetto-#{name}-#{screen}.png")
      File.delete(path) if File.exist?(path)
      [ screen, (path if screenshotter.call(page.url, hosts_of(page.url), path, size) && File.exist?(path)) ]
    end
    shots = paths.filter_map { |screen, path| "#{screen} (#{SCREENS[screen].tr(',', '×')}): #{path}" if path }
    raise Error, "Non sono riuscito a fotografare la pagina (Chrome non risponde?)." if shots.empty?

    palette = palette_of(paths.values.compact.first)
    fonts, colors = style_of(page.url)
    <<~TXT.strip
      Aspetto di #{page.url}

      Fotografie (guardale con Read; la parte alta è quella che si vede per prima):
      #{shots.map { |shot| "- #{shot}" }.join("\n")}

      Caratteri usati dallo stile (dal più usato):
      #{fonts.map { |font, count| "- #{font} (#{count})" }.join("\n").presence || '(nessuno trovato)'}

      Colori dominanti nella fotografia (quelli che si vedono davvero, con la parte di superficie):
      #{palette.map { |color, share| "- #{color} (#{share}%)" }.join("\n").presence || '(non calcolati)'}

      Colori scritti nello stile (dal più usato; possono comprendere colori predefiniti mai usati nella pagina):
      #{colors.map { |color, count| "- #{color} (#{count})" }.join("\n").presence || '(nessuno trovato)'}
    TXT
  end

  # Un foglio con le anteprime numerate di alcune foto (per un video, l'immagine di copertina, se c'è).
  def previews!(dir, url, numbers)
    outbox = outbox!(dir)
    chosen = find!(url, numbers, MAX_PREVIEWS)
    thumbs = chosen.map do |m|
      source = m.video? ? m.preview : m.url
      raise Error, "Il video #{m.number} non ha un'immagine di copertina: scaricalo e guardalo con fotogrammi." unless source

      fetch_media(source, File.join(outbox, "_anteprima-sito-#{m.number}"), MAX_IMAGE_SIZE, images_only: true)
    end
    sheet = File.join(outbox, "_anteprime-sito.jpg")
    labels = chosen.each_with_index.flat_map { |m, i| [ "-label", "#{m.number} · #{m.kind}", thumbs[i] ] }
    run_montage([ "montage", "-font", FONT, "-pointsize", "14", *labels, "-tile", "4x", "-geometry", "260x260>+8+8",
                  "-background", "white", "jpg:#{sheet}" ])
    "Anteprime salvate in #{sheet} (guardale con Read):\n" +
      chosen.map { |m| "#{m.number}. #{m.kind} · #{m.url}" }.join("\n")
  ensure
    thumbs&.each { |path| File.delete(path) if File.exist?(path) }
  end

  # Scarica foto e video nella cartella di lavoro: sito-<numero>-<nome>.<estensione giusta>.
  def download!(dir, url, numbers)
    outbox = outbox!(dir)
    find!(url, numbers, MAX_DOWNLOADS).map do |m|
      name = File.basename(URI(m.url).path, ".*").parameterize.first(40).presence || "file"
      fetch_media(m.url, File.join(outbox, "sito-#{m.number}-#{name}"), m.video? ? MAX_VIDEO_SIZE : MAX_IMAGE_SIZE)
    end
  end

  private

  # La cartella di lavoro di una chat o di una richiesta di proposte, come per Facebook.
  def outbox!(dir)
    FacebookMedia.outbox!(dir)
  rescue FacebookMedia::Error => e
    raise Error, e.message
  end

  # I nomi del sito di un indirizzo (con e senza «www.»): Chrome può collegarsi solo a quelli.
  def hosts_of(url)
    host = URI(url.to_s).host.to_s.downcase.delete_prefix("www.")
    [ host, "www.#{host}" ]
  end

  def site_uri!(url)
    uri = URI.parse(url.to_s.strip)
    unless uri.is_a?(URI::HTTP) && uri.host && @hosts.include?(uri.host.downcase) && uri.userinfo.nil?
      sites = @hosts.reject { |host| host.start_with?("www.") }
      raise Error, "Si leggono solo le pagine #{sites.one? ? 'del sito' : 'dei siti'} di contesto (#{sites.join(', ')}): #{url}"
    end

    uri.fragment = nil
    uri
  rescue URI::InvalidURIError
    raise Error, "Indirizzo non valido: #{url}"
  end

  # La pagina e l'indirizzo finale, seguendo i rimandi solo dentro il sito di contesto.
  def fetch_page(uri)
    Tempfile.create("pagina") do |file|
      final = get(uri, MAX_PAGE_SIZE, file.path) { |next_uri| site_uri!(next_uri.to_s) }
      # Il sito ha risposto, dall'indirizzo finale: ora la pagina vera, dopo il JavaScript (se Chrome c'è).
      html = renderer&.call(final.to_s, hosts_of(final)).presence || File.read(file.path, encoding: "UTF-8")
      [ html.scrub, final ]
    end
  end

  def parse(html, base)
    doc = Nokogiri::HTML(html)
    base = absolute(doc.at("base[href]")&.[]("href"), base) || base
    found = []
    add = lambda do |kind, value, description = nil, preview = nil|
      url = absolute(value, base) or return
      return if url.to_s.match?(SKIPPED) || found.any? { |f| f[:url] == url.to_s }

      found << { kind:, url: url.to_s, description: description.to_s.squish, preview: absolute(preview, base)&.to_s }
    end

    doc.css("meta[property='og:image'], meta[name='twitter:image']").each { |m| add.("foto", m["content"], "immagine di anteprima della pagina") }
    doc.css("img").each do |img|
      add.("foto", largest(img["srcset"]) || img["data-src"] || img["src"], img["alt"].presence || img["title"])
    end
    doc.css("picture source[srcset]").each { |source| add.("foto", largest(source["srcset"])) }
    doc.css("video").each do |video|
      sources = [ video["src"], *video.css("source").map { |s| s["src"] } ].compact
      add.("video", sources.first, video["title"] || video["aria-label"], video["poster"]) if sources.any?
    end
    doc.css("meta[property='og:video'], meta[property='og:video:url']").each { |m| add.("video", m["content"]) }
    # Le immagini messe come sfondo (style="background-image: url(…)"), frequenti nei siti fatti con JavaScript.
    doc.css("[style*='url(']").each do |element|
      element["style"].scan(/url\(\s*['"]?([^'")]+)['"]?\s*\)/).flatten.each do |value|
        heading = element.at("h1, h2, h3, h4")&.text
        text = element.xpath(".//text()").map(&:text).join(" ")
        add.("foto", value, element["aria-label"] || element["title"] || (heading || text).squish.truncate(80).presence)
      end
    end
    doc.css("a[href]").each do |a|
      kind = link_kind(a["href"])
      add.(kind, a["href"], a.text.presence || a["title"]) if kind
    end

    media = found.first(MAX_MEDIA).each_with_index.map do |f, i|
      Media.new(number: i + 1, kind: f[:kind], url: f[:url], description: f[:description], preview: f[:preview])
    end
    site = hosts_of(base)
    links = doc.css("a[href]").filter_map { |a| absolute(a["href"], base) }
               .select { |u| site.include?(u.host.to_s.downcase) && !u.path.to_s.match?(/#{VIDEO}|#{IMAGE}|#{SKIPPED}/) }
               .map { |u| u.tap { |x| x.fragment = nil }.to_s }.uniq.reject { |u| u == base.to_s }.first(MAX_LINKS)
    Page.new(url: base.to_s, title: doc.at("title")&.text.to_s.squish, media:, links:, text: visible_text(doc))
  end

  # Caratteri e colori più usati, dagli stili della pagina: quelli scritti nella pagina e i fogli di stile del sito.
  def style_of(url)
    doc = Nokogiri::HTML(@documents.fetch(url.to_s))
    css = doc.css("style").map(&:text)
    doc.css("link[rel~='stylesheet'][href]").filter_map { |link| absolute(link["href"], url) }
       .select { |u| hosts_of(url).include?(u.host.to_s.downcase) }.first(MAX_STYLESHEETS).each do |sheet|
      Tempfile.create("stile") do |file|
        get(sheet, MAX_STYLESHEET_SIZE, file.path) { |next_uri| site_uri!(next_uri.to_s) }
        css << File.read(file.path, encoding: "UTF-8").scrub
      end
    rescue Error
      next
    end
    css << doc.css("[style]").map { |element| element["style"] }.join(";")

    fonts = Hash.new(0)
    doc.css("link[href*='fonts.googleapis.com']").each do |link|
      URI.decode_www_form(URI(link["href"]).query.to_s).each { |key, value| fonts["#{value.split(':').first.tr('+', ' ')} (Google Fonts)"] += 1 if key == "family" }
    rescue URI::Error, ArgumentError
      next
    end
    text = css.join("\n")
    text.scan(/font-family\s*:\s*([^;}{]+)/i).flatten.each do |families|
      family = families.split(",").first.to_s.strip.delete("\"'")
      fonts[family] += 1 if family.present? && !family.start_with?("var(", "inherit", "-apple-system")
    end

    colors = Hash.new(0)
    text.scan(/#(?:[0-9a-f]{6}|[0-9a-f]{3})\b/i).each { |hex| colors[normalize_hex(hex)] += 1 }
    text.scan(/rgba?\(\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})/i).each { |r, g, b| colors[format("#%02X%02X%02X", r.to_i.clamp(0, 255), g.to_i.clamp(0, 255), b.to_i.clamp(0, 255))] += 1 }
    # hsl(…) e le variabili alla Tailwind («--primary: 345 45% 33%»).
    text.scan(/(?:hsla?\(|--[\w-]+\s*:\s*)\s*(\d{1,3}(?:\.\d+)?)(?:deg)?[\s,]+(\d{1,3}(?:\.\d+)?)%[\s,]+(\d{1,3}(?:\.\d+)?)%/i).each do |h, s, l|
      colors[hsl_to_hex(h.to_f, s.to_f, l.to_f)] += 1
    end
    [ fonts.sort_by { |_, count| -count }.first(8), colors.sort_by { |_, count| -count }.first(14) ]
  end

  # I colori dominanti di una fotografia, con ImageMagick: [["#EAE3D9", 30], …], dal più esteso.
  def palette_of(path)
    return [] unless path

    output, status = Open3.capture2("convert", path, "-resize", "300x", "-colors", "10", "-format", "%c", "histogram:info:-")
    return [] unless status.success?

    counts = output.lines.filter_map { |line| [ line[/#[0-9A-F]{6}/i]&.upcase, line[/\A\s*(\d+):/, 1].to_i ] if line.include?("#") }
    total = counts.sum(&:last).nonzero? or return []
    counts.sort_by { |_, count| -count }.map { |hex, count| [ hex, (count * 100.0 / total).round ] }.reject { |_, share| share.zero? }
  rescue Errno::ENOENT
    []
  end

  def normalize_hex(hex)
    hex = hex.delete("#").upcase
    hex = hex.chars.map { |c| c * 2 }.join if hex.size == 3
    "##{hex}"
  end

  def hsl_to_hex(h, s, l)
    s /= 100.0
    l /= 100.0
    c = (1 - (2 * l - 1).abs) * s
    x = c * (1 - ((h / 60.0) % 2 - 1).abs)
    m = l - c / 2
    r, g, b = case (h % 360) / 60
              when 0...1 then [ c, x, 0 ]
              when 1...2 then [ x, c, 0 ]
              when 2...3 then [ 0, c, x ]
              when 3...4 then [ 0, x, c ]
              when 4...5 then [ x, 0, c ]
              else [ c, 0, x ]
              end
    format("#%02X%02X%02X", ((r + m) * 255).round, ((g + m) * 255).round, ((b + m) * 255).round)
  end

  # Il testo che vede un visitatore (senza script, stili e menu nascosti), per Claude: WebFetch sui siti fatti
  # con JavaScript a volte non vede niente.
  def visible_text(doc)
    body = doc.at("body")&.dup or return ""
    body.css("script, style, noscript, template, svg, [hidden], [aria-hidden='true']").each(&:remove)
    body.css("br, p, div, li, h1, h2, h3, h4, h5, h6, section, article, header, footer, tr").each { |node| node.after("\n") }
    body.text.gsub(/[ \t\u00a0]+/, " ").gsub(/\s*\n\s*/, "\n").strip.first(MAX_TEXT)
  end

  # Un collegamento diretto a una foto o a un video (per esempio la foto grande di una galleria).
  def link_kind(href)
    path = URI.parse(href.to_s.strip).path.to_s
    if path.match?(VIDEO) then "video"
    elsif path.match?(IMAGE) then "foto"
    end
  rescue URI::Error
    nil
  end

  # L'immagine più grande di un srcset («a.jpg 480w, b.jpg 1080w»).
  def largest(srcset)
    candidates = srcset.to_s.split(/,\s+/).map { |entry| entry.strip.split(/\s+/) }.select { |url, _| url.present? }
    candidates.max_by { |_, size| size.to_f }&.first
  end

  def absolute(value, base)
    return if value.blank? || value.to_s.start_with?("data:", "javascript:", "mailto:", "tel:")

    uri = URI.join(base.to_s, value.to_s.strip.gsub(" ", "%20"))
    uri if uri.is_a?(URI::HTTP) && uri.host
  rescue URI::Error, ArgumentError
    nil
  end

  def find!(url, numbers, max)
    numbers = Array(numbers).map(&:to_s).uniq
    raise Error, "Indica da 1 a #{max} numeri." unless numbers.size.between?(1, max)
    raise Error, "I numeri sono quelli dell'elenco di «sito pagina»." unless numbers.all? { |n| n.match?(/\A\d{1,3}\z/) }

    media = page(url).media
    numbers.map do |n|
      media.find { |m| m.number == n.to_i } or raise Error, "Nella pagina non c'è il numero #{n} (ce ne sono #{media.size})."
    end
  end

  # Scarica nel file «base + estensione giusta»; prima in un file «_…» provvisorio, rinominato solo se va bene.
  def fetch_media(url, base, max_size, images_only: false)
    partial = File.join(File.dirname(base), "_scarico-#{File.basename(base)}")
    get(URI(url), max_size, partial)
    type = Marcel::MimeType.for(Pathname(partial))
    extension = EXTENSIONS[type]
    raise Error, "Il file non è una foto o un video utilizzabile (#{type}): #{url}" unless extension
    raise Error, "Il file non è un'immagine (#{type}): #{url}" if images_only && !type.start_with?("image/")

    target = "#{base}#{extension}"
    File.rename(partial, target)
    target
  ensure
    File.delete(partial) if partial && File.exist?(partial)
  end

  # Una richiesta GET con i rimandi gestiti qui, uno per uno: ogni indirizzo dev'essere pubblico
  # (e, se c'è il blocco, passare il suo controllo). Restituisce l'indirizzo finale.
  def get(uri, max_size, path, &check)
    (MAX_REDIRECTS + 1).times do
      raise Error, "Indirizzo non valido: #{uri}" unless uri.is_a?(URI::HTTP) && uri.host

      response = (requester || method(:http_request)).call(uri, public_address!(uri.host), max_size, path)
      case response.code.to_i
      when 200 then return uri
      when 301, 302, 303, 307, 308
        uri = URI.join(uri.to_s, response.location.to_s)
        check&.call(uri)
      else raise Error, "Il sito ha risposto con l'errore HTTP #{response.code}: #{uri}"
      end
    end
    raise Error, "Troppi rimandi: #{uri}"
  rescue URI::Error
    raise Error, "Indirizzo non valido: #{uri}"
  end

  # Il primo indirizzo IP del nome, solo se è pubblico: niente rete locale, niente questo computer.
  def public_address!(host)
    addresses = resolver.call(host).map { |a| IPAddr.new(a) }
    raise Error, "Il nome #{host} non esiste." if addresses.empty?
    if addresses.any? { |a| a.private? || a.loopback? || a.link_local? || a.to_i.zero? || a.to_s.start_with?("0.", "169.254.") || multicast?(a) }
      raise Error, "#{host} non è un indirizzo pubblico."
    end

    addresses.first.to_s
  rescue IPAddr::InvalidAddressError
    raise Error, "Il nome #{host} non ha un indirizzo valido."
  end

  def multicast?(address)
    (address.ipv4? ? IPAddr.new("224.0.0.0/4") : IPAddr.new("ff00::/8")).include?(address)
  end

  # La richiesta vera, all'indirizzo IP già controllato (così un secondo controllo del nome non può portare altrove).
  def http_request(uri, ip, max_size, path)
    http = Net::HTTP.new(uri.host, uri.port)
    http.ipaddr = ip
    http.use_ssl = uri.is_a?(URI::HTTPS)
    http.open_timeout = 15
    http.read_timeout = 120
    http.start do
      request = Net::HTTP::Get.new(uri, "User-Agent" => "TinyTales")
      http.request(request) do |response|
        if response.is_a?(Net::HTTPOK)
          raise Error, "Il file supera il limite di #{max_size / 1.megabyte} MB: #{uri}" if response.content_length.to_i > max_size

          written = 0
          File.open(path, "wb") do |file|
            response.read_body do |chunk|
              written += chunk.bytesize
              raise Error, "Il file supera il limite di #{max_size / 1.megabyte} MB: #{uri}" if written > max_size

              file.write(chunk)
            end
          end
        end
        return Response.new(code: response.code, location: response["location"], content_type: response["content-type"])
      end
    end
  rescue SocketError, Timeout::Error, Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH, OpenSSL::SSL::SSLError => e
    raise Error, "Il sito non risponde (#{e.class.name.demodulize}): riprova tra poco."
  end

  def run_montage(cmd)
    output, status = Open3.capture2e(*cmd)
    raise Error, "Non sono riuscito a comporre le anteprime: #{output.lines.last(3).join.strip}" unless status.success?
  rescue Errno::ENOENT
    raise Error, "ImageMagick (montage) non è installato."
  end
end
