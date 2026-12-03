require "open3"
require "socket"
require "tmpdir"
require "uri"
require_relative "video"

module Assistant
  # Trasforma in immagine una grafica che Claude scrive come pagina HTML e CSS nella cartella di lavoro
  # (bin/assistant grafica): la «fotografa» Google Chrome senza finestra, alla misura del formato scelto.
  # Con HTML e CSS Claude ha una tipografia vera, impaginazioni a griglia, sfumature, trasparenze, maschere,
  # filtri sulle foto e grana: molto più di quanto si riesca a comporre con ImageMagick.
  #
  # Chrome non legge mai i file direttamente: la pagina gli arriva da un piccolo server su 127.0.0.1 che risponde
  # solo con i file ammessi anche per i video (contesto dell'organizzazione, risorse dell'assistente, allegati dei post,
  # cartella di lavoro), con estensioni di un elenco fisso e mai i segreti. Da una pagina servita così Chrome non può
  # aprire i file:// e, con il proxy finto e la risoluzione dei nomi bloccata, non raggiunge internet.
  class Graphic
    class Error < StandardError; end

    CHROME = ENV.fetch("CHROME_BIN", "google-chrome")
    TIMEOUT = 90
    FORMATS = Video::FORMATS
    OUTPUT_NAME = /\A_?[\p{L}\p{N}][\p{L}\p{N}_-]*\.(png|jpe?g)\z/
    THUMB_WIDTH = 300
    # Estensione → tipo dei file che la pagina può usare (l'HTML solo per la pagina e le sue compagne nella cartella di lavoro).
    TYPES = { ".html" => "text/html; charset=utf-8", ".css" => "text/css; charset=utf-8", ".svg" => "image/svg+xml",
              ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg", ".webp" => "image/webp",
              ".gif" => "image/gif", ".ttf" => "font/ttf", ".otf" => "font/otf", ".woff" => "font/woff",
              ".woff2" => "font/woff2" }.freeze

    attr_reader :output, :refused

    # page: la pagina HTML nella cartella di lavoro; name: il file da creare (.png o .jpg, nella stessa cartella);
    # format: uno di FORMATS; transparent: sfondo trasparente (solo PNG), per i livelli dei video.
    def initialize(page, name, format = "4:5", transparent: false)
      @page = Video.real_path(page)
      @outbox = Video.outbox_of(@page)
      raise Error, "La pagina deve essere un file .html: #{page}" unless File.extname(@page).downcase == ".html"
      raise Error, "Nome del file da creare non valido (lettere, numeri, - e _, .png o .jpg; con «_» davanti per i file intermedi): #{name}" unless name.to_s.match?(OUTPUT_NAME)
      raise Error, "Formato sconosciuto: #{format} (#{FORMATS.keys.join(', ')})" unless FORMATS.key?(format)
      raise Error, "Lo sfondo trasparente funziona solo con un file .png." if transparent && !name.end_with?(".png")

      @width, @height = FORMATS.fetch(format)
      @transparent = transparent
      @output = File.join(@outbox, name)
      @refused = []
    end

    def render!
      # La cartella temporanea sta nella cartella di lavoro, non in /tmp: nelle chat le regole di ImageMagick
      # permettono di scrivere solo lì. Il «_» la segna come intermedia, e alla fine si cancella.
      Dir.mktmpdir("_grafica-", @outbox) do |tmp|
        shot = File.join(tmp, "grafica.png")
        serve do |port|
          chrome!(tmp, shot, "http://127.0.0.1:#{port}#{URI::DEFAULT_PARSER.escape(@page)}")
        end
        raise Error, "Chrome non ha prodotto l'immagine." unless File.exist?(shot)

        finish!(shot)
      end
      self
    end

    def summary
      base = File.basename(@output, ".*")
      thumb = File.join(@outbox, "_miniatura-#{base}.png")
      text = "Grafica salvata in #{@output} (#{@width}×#{@height}): guardala con Read a piena risoluzione. " \
             "La miniatura larga #{THUMB_WIDTH} px, come la vede chi scorre sul telefono, è in #{thumb}: " \
             "guarda anche quella, deve colpire ancora."
      return text if @refused.empty?

      "#{text}\nAttenzione, questi file la pagina non li ha potuti usare (non esistono, oppure non sono fra quelli " \
        "ammessi: contesto, risorse, allegati dei post, cartella di lavoro; nessun indirizzo web):\n" +
        @refused.uniq.first(10).map { |path| "- #{path}" }.join("\n")
    end

    # Il file che il server può dare per un indirizzo, oppure nil.
    def allowed_file(request_path)
      path = URI::DEFAULT_PARSER.unescape(request_path.to_s.split(/[?#]/).first.to_s)
      return nil unless path.start_with?("/") && !path.include?("\0")

      real = File.realpath(path)
      return nil unless File.file?(real) && Video::FORBIDDEN.none? { |pattern| real.match?(pattern) }

      ext = File.extname(real).downcase
      return (real.start_with?("#{File.realpath(@outbox)}/") ? real : nil) if ext == ".html"
      return real if TYPES.key?(ext) && roots.any? { |root| real.start_with?("#{root}/") }

      # Gli allegati dei post: in Active Storage, senza estensione; il formato lo dice l'app.
      storage = storage_root
      if ext.empty? && storage && real.start_with?("#{storage}/") && Video.stored_extension
        stored = Video.stored_extension.call(real).to_s.downcase
        return real if TYPES.key?(stored) && stored != ".html"
      end
      nil
    rescue Errno::ENOENT, Errno::EACCES, Errno::ENOTDIR, ArgumentError
      nil
    end

    private

    def roots
      @roots ||= [ Video.context_root, File.join(Video::APP_ROOT, "lib/assistant/risorse"), @outbox ].compact
                   .select { |root| File.exist?(root) }.map { |root| File.realpath(root) }
    end

    def storage_root = (File.exist?(Video.storage_root) ? File.realpath(Video.storage_root) : nil)

    def content_type(real)
      ext = File.extname(real).downcase
      ext = Video.stored_extension.call(real).to_s.downcase if ext.empty? && Video.stored_extension
      TYPES.fetch(ext, "application/octet-stream")
    end

    # Un server minimo, solo GET, solo i file ammessi, solo su 127.0.0.1, vivo per il tempo della fotografia.
    def serve
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        loop do
          client = server.accept
          Thread.new(client) { |socket| answer(socket) }
        end
      rescue IOError, Errno::EBADF
        nil
      end
      yield server.addr[1]
    ensure
      server&.close
      thread&.kill
    end

    def answer(socket)
      line = socket.gets.to_s
      while (header = socket.gets) && header != "\r\n"; end
      method, target = line.split(" ", 3)
      real = method == "GET" ? allowed_file(target) : nil
      if real
        body = File.binread(real)
        socket.write("HTTP/1.1 200 OK\r\nContent-Type: #{content_type(real)}\r\nContent-Length: #{body.bytesize}\r\n" \
                     "Cache-Control: no-store\r\nConnection: close\r\n\r\n")
        socket.write(body)
      else
        @refused << URI::DEFAULT_PARSER.unescape(target.to_s) unless target.to_s.end_with?("/favicon.ico")
        socket.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
      end
    rescue StandardError
      nil
    ensure
      socket.close rescue nil
    end

    def chrome!(tmp, shot, url)
      cmd = [ CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run", "--no-default-browser-check",
              "--disable-extensions", "--disable-background-networking", "--disable-sync", "--disable-component-update",
              "--mute-audio", "--force-device-scale-factor=1", "--user-data-dir=#{tmp}/profilo-chrome",
              # Niente internet: ogni indirizzo che non è il server locale passa da un proxy che non esiste.
              "--proxy-server=127.0.0.1:9", "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1",
              "--window-size=#{@width},#{@height}", "--virtual-time-budget=8000",
              *("--default-background-color=00000000" if @transparent), "--screenshot=#{shot}", url ]
      Open3.popen2e(*cmd, pgroup: true) do |stdin, output, wait|
        stdin.close
        reader = Thread.new { output.read }
        unless wait.join(TIMEOUT)
          Process.kill("KILL", -wait.pid) rescue nil
          raise Error, "Chrome ci ha messo più di #{TIMEOUT} secondi: semplifica la pagina."
        end
        log = reader.value.to_s
        raise Error, "Chrome non è riuscito a fotografare la pagina: #{log.lines.last(2).join.strip}" unless wait.value.success?
      end
    rescue Errno::ENOENT
      raise Error, "Google Chrome (#{CHROME}) non è installato."
    end

    # La misura esatta, i metadati tolti, il JPEG se richiesto, e la miniatura per il controllo «da telefono».
    def finish!(shot)
      jpeg = !@output.end_with?(".png")
      run([ "convert", shot, "-crop", "#{@width}x#{@height}+0+0", "+repage", "-strip",
            *(jpeg ? [ "-background", "white", "-flatten", "-quality", "92" ] : []), @output ])
      thumb = File.join(@outbox, "_miniatura-#{File.basename(@output, '.*')}.png")
      run([ "convert", @output, "-resize", "#{THUMB_WIDTH}x", "-strip", thumb ])
    end

    def run(cmd)
      out, status = Open3.capture2e(*cmd)
      raise Error, "ImageMagick non è riuscito a salvare la grafica: #{out.lines.last(2).join.strip}" unless status.success?
    rescue Errno::ENOENT
      raise Error, "ImageMagick non è installato."
    end
  end
end
