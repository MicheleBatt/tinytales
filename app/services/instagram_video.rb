require "open3"

# Prepara, se serve, una copia di un video del post solo per Instagram, al momento della pubblicazione, senza toccare
# il file dell'app (proposta di Michele del 12/12/2026). Due modi:
#
# - :light, per il caricamento diretto: Instagram elabora il video mentre lo riceve e, se ci mette più di ~30 secondi,
#   lo rifiuta (ProcessingFailedError); un file più leggero si elabora prima. Copia H.264 con colori standard (yuv420p),
#   al massimo 1080 pixel di larghezza e LIGHT_KBPS di dati al secondo, audio AAC a 128 kbit/s; se il video è già così
#   leggero si carica l'originale.
# - :download, con il deposito temporaneo (VideoDepot): Instagram scarica il video ed elabora con calma, quindi va
#   l'originale, ricco come per Facebook (scelta di Michele del 13/12/2026). La copia si fa solo se il video è fuori
#   dalle specifiche dei reel di Instagram: H.264 con audio AAC, al massimo 1920 pixel di larghezza e 25 Mbit/s.
class InstagramVideo
  class Error < StandardError; end

  FFMPEG = ENV.fetch("FFMPEG_BIN", "ffmpeg")
  FFPROBE = ENV.fetch("FFPROBE_BIN", "ffprobe")
  MAX_WIDTH = 1080
  # Video sopra questi kbit/s si alleggeriscono (la copia sta sotto LIGHT_KBPS); sotto si caricano come sono.
  LIGHT_KBPS = 3500
  TIMEOUT = 300
  IMAGE_CODECS = %w[mjpeg png gif webp bmp tiff].freeze
  # Le specifiche dei reel di Instagram (con un po' di margine sotto i 25 Mbit/s) e la copia quando non le rispetta.
  DOWNLOAD_MAX_WIDTH = 1920
  DOWNLOAD_MAX_KBPS = 24_000
  DOWNLOAD_COPY_KBPS = 12_000
  # Un reel di Instagram pesa al massimo 300 MB: oltre, la copia si fa con i kbit/s che stanno in DOWNLOAD_TARGET_MB.
  DOWNLOAD_MAX_BYTES = 290 * 1024 * 1024
  DOWNLOAD_TARGET_MB = 260

  # Le caratteristiche del video: { codec:, pix_fmt:, width:, height:, kbps: } (kbps: di tutto il file).
  def self.probe(path)
    output, status = Open3.capture2(FFPROBE, "-v", "error", "-select_streams", "v:0",
                                    "-show_entries", "stream=codec_name,pix_fmt,width,height:format=bit_rate,duration",
                                    "-of", "json", path.to_s)
    raise Error, "il video non si legge" unless status.success?

    data = JSON.parse(output)
    stream = Array(data["streams"]).first
    # ffprobe legge anche un'immagine come un «video» di un fotogramma: un video vero dura almeno mezzo secondo.
    if stream.nil? || IMAGE_CODECS.include?(stream["codec_name"]) || data.dig("format", "duration").to_f < 0.5
      raise Error, "il file non contiene video"
    end

    { codec: stream["codec_name"], pix_fmt: stream["pix_fmt"], width: stream["width"].to_i, height: stream["height"].to_i,
      kbps: data.dig("format", "bit_rate").to_i / 1000, audio: audio_codec(path),
      seconds: data.dig("format", "duration").to_f, bytes: File.size(path) }
  rescue JSON::ParserError
    raise Error, "il video non si legge"
  end

  # Il codec della prima traccia audio, o nil se il video non ha audio.
  def self.audio_codec(path)
    output, status = Open3.capture2(FFPROBE, "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name",
                                    "-of", "csv=p=0", path.to_s)
    status.success? ? output.strip.presence : nil
  end

  # Va bene così com'è per il caricamento diretto: H.264, colori standard, non troppo largo e non troppo pesante.
  def self.light?(info)
    info[:codec] == "h264" && info[:pix_fmt] == "yuv420p" && info[:width] <= MAX_WIDTH && info[:kbps].between?(1, LIGHT_KBPS)
  end

  # Va bene così com'è per Instagram che lo scarica dal deposito: dentro le specifiche dei reel.
  def self.downloadable?(info)
    info[:codec] == "h264" && %w[yuv420p yuvj420p].include?(info[:pix_fmt]) && [ nil, "aac" ].include?(info[:audio]) &&
      info[:width] <= DOWNLOAD_MAX_WIDTH && info[:kbps].between?(1, DOWNLOAD_MAX_KBPS) &&
      info[:bytes].to_i <= DOWNLOAD_MAX_BYTES
  end

  # I kbit/s del video nella copia per il deposito: di solito DOWNLOAD_COPY_KBPS, meno se un video lungo supererebbe
  # il peso massimo di Instagram (192 kbit/s vanno all'audio).
  def self.download_kbps(info)
    fitting = (DOWNLOAD_TARGET_MB * 8 * 1024 / [ info[:seconds], 1 ].max).floor - 192
    [ DOWNLOAD_COPY_KBPS, fitting ].min.clamp(500, DOWNLOAD_COPY_KBPS)
  end

  # Scrive in target la copia e restituisce target; nil se l'originale va già bene.
  def self.prepare!(source, target, mode: :light)
    info = probe(source)
    if mode == :download
      return if downloadable?(info)

      encode(source, target, width: DOWNLOAD_MAX_WIDTH, crf: 18, video_kbps: download_kbps(info), audio: "192k")
    else
      return if light?(info)

      encode(source, target, width: MAX_WIDTH, crf: 21, video_kbps: LIGHT_KBPS - 500, audio: "128k") # il resto all'audio e al margine
    end
    target
  end

  def self.encode(source, target, width:, crf:, video_kbps:, audio:)
    run(FFMPEG, "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", source.to_s,
        "-map", "0:v:0", "-map", "0:a:0?",
        # Gamma dei colori «tv» (16–235), quella standard dei video: i file a gamma piena (yuvj420p) li converte.
        "-vf", "scale='min(#{width},iw)':-2:out_range=tv,format=yuv420p", "-pix_fmt", "yuv420p", "-color_range", "tv",
        "-c:v", "libx264", "-preset", "fast", "-crf", crf.to_s, "-profile:v", "high",
        "-maxrate", "#{video_kbps}k", "-bufsize", "#{video_kbps}k",
        "-c:a", "aac", "-b:a", audio, "-ac", "2", "-movflags", "+faststart", "-f", "mp4", "file:#{target}")
  end

  def self.run(*command)
    Open3.popen3(*command, pgroup: true) do |stdin, _stdout, stderr, wait|
      stdin.close
      errors = Thread.new { stderr.read }
      unless wait.join(TIMEOUT)
        Process.kill("KILL", -wait.pid) rescue nil
        raise Error, "la preparazione del video ci ha messo più di #{TIMEOUT / 60} minuti"
      end
      raise Error, "preparazione del video non riuscita (#{errors.value.lines.first.to_s.strip})" unless wait.value.success?
    end
  end
end
