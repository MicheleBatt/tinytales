require_relative "video"

module Assistant
  # Oscura i volti di uno spezzone video, fotogramma per fotogramma, per poterlo usare in un post (scelta di Michele
  # del 14/12/2026: prima un video con volti riconoscibili non si poteva usare). Claude scrive una ricetta JSON nella
  # cartella di lavoro:
  #
  #   { "video": "/percorso/concerto.mp4", "da": 57, "durata": 20, "uscita": "coro-oscurato.mp4",
  #     "escludi":  [ { "x": 0.52, "y": 0.05, "larghezza": 0.1, "altezza": 0.3 } ],
  #     "aggiungi": [ { "x": 0.31, "y": 0.40, "larghezza": 0.04, "altezza": 0.06, "da": 3, "a": 4.5 } ] }
  #
  # Le zone sono frazioni del fotogramma (0–1, dall'angolo in alto a sinistra), i tempi secondi dall'inizio dello
  # spezzone (senza «da» e «a» valgono per tutto lo spezzone). «escludi» toglie i volti trovati lì (per esempio i volti
  # dipinti dei quadri), «aggiungi» oscura a mano un volto sfuggito. Il riconoscimento lo fa YuNet (OpenCV) in
  # lib/assistant/volti/oscura_volti.py, con il Python dell'ambiente .venv del progetto (lo prepara bin/setup).
  #
  # Riusa i controlli dei file di Video (quali cartelle si leggono, formati, cartella di lavoro): un Video speciale
  # con una sola «scena».
  class FaceBlur < Video
    MAX_DURATION = Video::MAX_TOTAL
    FPS_OUT = 30
    MAX_SIDE = 1920
    ZONES = 20
    TIMEOUT = 600
    SCRIPT = File.join(APP_ROOT, "lib/assistant/volti/oscura_volti.py")
    MODEL = File.join(APP_ROOT, "lib/assistant/volti/face_detection_yunet_2023mar.onnx")

    def self.python = ENV.fetch("FACE_PYTHON", File.join(APP_ROOT, ".venv/bin/python"))

    attr_reader :report

    def render!
      unless File.executable?(self.class.python)
        raise Error, "Manca l'ambiente Python per riconoscere i volti (.venv): va preparato con bin/setup."
      end

      partial = File.join(outbox, "_oscuramento-#{File.basename(output)}")
      config = { ffmpeg: FFMPEG, input: input_args_for(@source), from: @from, duration: @length, width: @frame_w,
                 height: @frame_h, fps: FPS_OUT, output: partial, model: MODEL, audio: @has_audio,
                 exclude: @exclude, add: @add }
      @report = run(config)
      File.rename(partial, output)
      output
    ensure
      File.delete(partial) if partial && File.exist?(partial)
    end

    def summary
      r = @report
      seconds = r["faces_per_second"]
      gaps = busiest_gaps(r["gaps"]).map { |second, n| "#{second} s (#{n == 1 ? '1 volto' : "#{n} volti"})" }
      bin = File.join(APP_ROOT, "bin/assistant")
      [ "Video con i volti oscurati: #{output}",
        "#{@frame_w}×#{@frame_h}, #{num_it(r['frames'] / FPS_OUT.to_f)} s, #{@has_audio ? 'audio originale' : 'senza audio'}.",
        "Volti trovati: fino a #{r['max_faces']} per fotogramma; secondo per secondo: #{seconds.join(' ')}" \
        "#{"; #{r['frames_without_faces']} fotogrammi senza volti" if r['frames_without_faces'].positive?}.",
        (gaps.any? ? "Momenti con volti persi per più di mezzo secondo e ricostruiti (controllali per primi): #{gaps.join(' · ')}." :
                     "Nessun volto perso per più di mezzo secondo."),
        "Il riconoscimento automatico può sbagliare: ora CONTROLLA tu, come spiegano le istruzioni (#{bin} fotogrammi " \
        "#{output} 16, poi #{bin} fotogramma #{output} SECONDI sui momenti dubbi, ingrandendo i volti con un ritaglio). " \
        "Volti dipinti o di statue sfocati per sbaglio: «escludi»; un volto sfuggito: «aggiungi». Poi rifai." ].join("\n")
    end

    private

    # I secondi con più volti ricostruiti (al centro di ogni buco), al massimo 8, in ordine di tempo: [secondo, quanti].
    def busiest_gaps(gaps)
      gaps.map { |a, b| ((a + b) / 2).floor }.tally.max_by(8) { |_second, n| n }.sort
    end

    def validate!
      @inputs = []
      @filters = []
      name = @recipe["uscita"].to_s
      raise Error, "«uscita»: un nome come «coro-oscurato.mp4» (lettere, numeri, - e _, senza cartelle)." unless name.match?(OUTPUT_NAME)

      @output = File.join(outbox, name)
      @source = readable(@recipe["video"], VIDEOS, "«video»")
      ext = @extensions.fetch(@source)
      total = self.class.probe_duration(@source, ext)
      @from = number(@recipe.fetch("da", 0), "«da»", (0..[ total - 0.5, 0 ].max))
      @length = number(@recipe.fetch("durata", [ total - @from, MAX_DURATION ].min.floor(1)), "«durata»", (0.5..MAX_DURATION))
      @length = [ @length, total - @from ].min
      @frame_w, @frame_h = frame_size(@source, ext)
      @has_audio = self.class.audio?(@source, ext)
      @exclude = zones(@recipe.fetch("escludi", []), "escludi")
      @add = zones(@recipe.fetch("aggiungi", []), "aggiungi")
    end

    # La misura dei fotogrammi da lavorare: quella del video raddrizzato (i telefoni salvano spesso i video in
    # verticale come orizzontali ruotati), pari, con il lato lungo al massimo di MAX_SIDE pixel.
    def frame_size(path, ext)
      out, status = Open3.capture2e(FFPROBE, "-v", "error", "-protocol_whitelist", "file", "-f", VIDEOS.fetch(ext),
                                    "-select_streams", "v:0", "-show_entries",
                                    "stream=width,height,sample_aspect_ratio:stream_side_data=rotation:stream_tags=rotate",
                                    "-of", "json", "file:#{path}")
      raise Error, "Non riesco a leggere il video #{path}." unless status.success?

      stream = JSON.parse(out).dig("streams", 0) or raise Error, "Il file non ha immagini: #{path}"
      w, h = stream["width"].to_i, stream["height"].to_i
      sar = stream["sample_aspect_ratio"].to_s.split(":").map(&:to_f)
      w = (w * sar[0] / sar[1]).round if sar.size == 2 && sar.all?(&:positive?)
      rotation = (stream.dig("side_data_list", 0, "rotation") || stream.dig("tags", "rotate")).to_i
      w, h = h, w if (rotation.abs % 180) == 90
      raise Error, "Non riesco a leggere la misura del video #{path}." unless w.positive? && h.positive?

      k = [ MAX_SIDE.to_f / [ w, h ].max, 1 ].min
      [ even(w * k), even(h * k) ]
    end

    # Zone in frazioni del fotogramma → pixel; tempi in secondi dall'inizio dello spezzone.
    def zones(list, key)
      raise Error, "«#{key}»: una lista di al massimo #{ZONES} zone." unless list.is_a?(Array) && list.size <= ZONES

      list.each_with_index.map do |zone, i|
        label = "«#{key}», zona #{i + 1}"
        raise Error, "#{label}: un oggetto con x, y, larghezza, altezza (e se serve da, a)." unless zone.is_a?(Hash)

        x = number(zone["x"], "#{label}, «x»", (0..1))
        y = number(zone["y"], "#{label}, «y»", (0..1))
        w = number(zone["larghezza"], "#{label}, «larghezza»", (0.005..1))
        h = number(zone["altezza"], "#{label}, «altezza»", (0.005..1))
        from = number(zone.fetch("da", 0), "#{label}, «da»", (0..@length))
        to = number(zone.fetch("a", @length), "#{label}, «a»", (from..@length))
        { x: x * @frame_w, y: y * @frame_h, w: w * @frame_w, h: h * @frame_h, from:, to: }
      end
    end

    def run(config)
      Open3.popen3(self.class.python, "-I", SCRIPT, pgroup: true) do |stdin, stdout, stderr, wait|
        stdin.write(JSON.generate(config))
        stdin.close
        out = Thread.new { stdout.read }
        err = Thread.new { stderr.read }
        limit = [ TIMEOUT, (@length * 10).ceil ].max # circa 2–5 secondi per secondo di video, con margine
        unless wait.join(limit)
          Process.kill("KILL", -wait.pid) rescue nil
          raise Error, "L'oscuramento ci ha messo più di #{limit / 60} minuti: prova uno spezzone più corto."
        end
        unless wait.value.success?
          raise Error, "L'oscuramento dei volti non è riuscito:\n#{err.value.to_s.lines.last(6).join}"
        end

        JSON.parse(out.value.lines.last.to_s)
      end
    rescue JSON::ParserError
      raise Error, "L'oscuramento dei volti non ha restituito il riepilogo."
    end
  end
end
