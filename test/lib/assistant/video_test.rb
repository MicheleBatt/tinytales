require "test_helper"

class Assistant::VideoTest < ActiveSupport::TestCase
  RESOURCES = Rails.root.join("lib/assistant/risorse")
  LOGO = RESOURCES.join("logo_trasparente.png").to_s

  setup do
    @outbox = AssistantConversation::OUTBOX_ROOT.join(SecureRandom.uuid).tap(&:mkpath)
  end

  teardown { FileUtils.rm_rf(@outbox) }

  def recipe(data, name: "_ricetta.json")
    @outbox.join(name).tap { |path| path.write(data.is_a?(String) ? data : JSON.generate(data)) }.to_s
  end

  def scene(**extra) = { "immagine" => LOGO, "durata" => 2 }.merge(extra.transform_keys(&:to_s))

  def video(**extra)
    Assistant::Video.new(recipe({ "uscita" => "prova.mp4", "scene" => [ scene ] }.merge(extra.transform_keys(&:to_s))))
  end

  def refused(data, message)
    error = assert_raises(Assistant::Video::Error) { Assistant::Video.new(recipe(data)) }
    assert_match message, error.message
  end

  test "costruisce il comando: H.264 verticale, solo file locali con il formato scelto da noi, uscita nella cartella di lavoro" do
    v = video("scene" => [ scene("movimento" => "zoom-avanti", "transizione" => { "tipo" => "slideleft", "durata" => 0.5 }),
                           scene("movimento" => "scorri-destra") ])
    cmd = v.command

    assert_equal [ 1080, 1920 ], [ v.width, v.height ]
    assert_in_delta 3.5, v.duration
    assert_equal 2, cmd.count("-protocol_whitelist")
    assert_equal [ "file" ], cmd.each_cons(2).select { |a, _| a == "-protocol_whitelist" }.map(&:last).uniq
    assert_includes cmd, "file:#{LOGO}"
    assert_equal "file:#{@outbox}/prova.mp4", cmd.last
    assert_includes cmd.join(" "), "libx264"
    assert_match "xfade=transition=slideleft:duration=0.5:offset=1.5", cmd[cmd.index("-filter_complex") + 1]
  end

  test "senza indicazioni il ritmo è calmo: transizioni di 1,4 secondi, più brevi solo se le scene sono corte" do
    v = video("scene" => [ scene("durata" => 6), scene("durata" => 6, "transizione" => { "tipo" => "dissolve" }), scene("durata" => 6) ])
    graph = v.command[v.command.index("-filter_complex") + 1]
    assert_match "xfade=transition=fade:duration=1.4:offset=4.6", graph
    assert_match "xfade=transition=dissolve:duration=1.4:offset=9.2", graph
    assert_in_delta 15.2, v.duration

    short = video("scene" => [ scene("durata" => 1), scene("durata" => 6) ])
    assert_match "xfade=transition=fade:duration=0.5:offset=0.5", short.command.join(" "), "metà della scena più breve"

    slow = video("scene" => [ scene("durata" => 7, "transizione" => { "tipo" => "fade", "durata" => 2.5 }), scene("durata" => 7) ])
    assert_match "xfade=transition=fade:duration=2.5:", slow.command.join(" ")
    assert_raises(Assistant::Video::Error) { video("scene" => [ scene("transizione" => { "tipo" => "fade", "durata" => 2.6 }), scene ]) }
  end

  test "il video parte sempre sulla prima scena: la dissolvenza iniziale non si usa, quella finale sì" do
    v = video("dissolvenza_iniziale" => 1.5, "dissolvenza_finale" => 1, "scene" => [ scene("durata" => 6) ])
    graph = v.command[v.command.index("-filter_complex") + 1]
    assert_no_match(/fade=t=in:st=0/, graph.split(";").last, "niente schermo nero all'inizio")
    assert_match "fade=t=out:st=5:d=1", graph
    v.instance_variable_set(:@output, LOGO)
    assert_includes v.summary, "la «dissolvenza_iniziale» non si usa"

    assert_not_includes video("scene" => [ scene ]).tap { |x| x.instance_variable_set(:@output, LOGO) }.summary, "dissolvenza_iniziale"
  end

  test "un taglio unisce le scene senza transizione e senza accorciarle" do
    v = video("scene" => [ scene("transizione" => "taglio"), scene ])
    assert_in_delta 4, v.duration
    assert_match "concat=n=2", v.command.join(" ")
  end

  test "scritte che entrano in scena, musica e formato 4:5" do
    @outbox.join("canzone.mp3").write("finta")
    v = video("formato" => "4:5", "musica" => { "file" => @outbox.join("canzone.mp3").to_s, "volume" => 0.6 },
              "scene" => [ scene("livelli" => [ { "immagine" => LOGO, "inizio" => 0.5, "entrata" => "dal-basso", "fine" => 1.5 } ]) ])
    graph = v.command[v.command.index("-filter_complex") + 1]

    assert_equal [ 1080, 1350 ], [ v.width, v.height ]
    assert_match "overlay=", graph
    assert_match "enable='gte(t,0.5)'", graph
    assert_match "fade=t=out:st=1.5", graph
    assert_match "volume=0.6", graph
    assert_includes v.command, "[a]"
    assert_includes v.command, "mp3"
  end

  test "la ricetta deve stare nella cartella di lavoro di una chat o delle proposte" do
    outside = Rails.root.join("tmp", "_ricetta-#{SecureRandom.hex(4)}.json")
    outside.write(JSON.generate("uscita" => "x.mp4", "scene" => [ scene ]))
    error = assert_raises(Assistant::Video::Error) { Assistant::Video.new(outside.to_s) }
    assert_match "cartella di lavoro", error.message
  ensure
    outside&.delete if outside&.exist?
  end

  test "il video esce solo con un nome semplice, senza cartelle" do
    [ "../x.mp4", "/tmp/x.mp4", "sotto/x.mp4", "x.mov", "-y.mp4", "" ].each do |name|
      refused({ "uscita" => name, "scene" => [ scene ] }, "uscita")
    end
  end

  test "legge solo file delle cartelle previste, mai i segreti né file fuori" do
    secret_dir = Rails.root.join("config")
    [ "/etc/passwd.png", "#{Dir.home}/.ssh/id_rsa", "#{@outbox}/../../../config/master.key",
      secret_dir.join("credentials.yml.enc").to_s, "relativo.png" ].each do |path|
      refused({ "uscita" => "x.mp4", "scene" => [ scene("immagine" => path) ] }, /immagine|File non trovato|percorso assoluto/)
    end

    # un collegamento nella cartella di lavoro non porta fuori
    link = @outbox.join("foto.png")
    File.symlink("/etc/hostname", link)
    refused({ "uscita" => "x.mp4", "scene" => [ scene("immagine" => link.to_s) ] }, "solo file del contesto")
  end

  test "formati ammessi in base al tipo di file" do
    @outbox.join("testo.txt").write("ciao")
    @outbox.join("lista.m3u8").write("#EXTM3U\nfile:/etc/passwd\n")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("immagine" => @outbox.join("testo.txt").to_s) ] }, "formato non ammesso")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("immagine" => nil, "video" => @outbox.join("lista.m3u8").to_s) ] },
            "formato non ammesso")
  end

  test "nel filtro entrano solo numeri e parole degli elenchi" do
    refused({ "uscita" => "x.mp4", "scene" => [ scene("durata" => "2[x];movie=/etc/passwd") ] }, "durata")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("movimento" => "fermo,drawtext=text=x") ] }, "movimento")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("transizione" => "fade:offset=0"), scene ] }, "transizione")
    refused({ "uscita" => "x.mp4", "sfondo" => "white:x=1", "scene" => [ scene ] }, "colore")
    refused({ "uscita" => "x.mp4", "formato" => "8k", "scene" => [ scene ] }, "formato")
  end

  test "limiti di durata, scene e transizioni" do
    refused({ "uscita" => "x.mp4", "scene" => [] }, "scene")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("durata" => 20) ] }, "durata")
    long = Array.new(5) { scene("durata" => 14, "transizione" => "taglio") }
    assert_equal 70, Assistant::Video.new(recipe({ "uscita" => "x.mp4", "scene" => long })).duration, "oltre i 60 secondi si può"
    refused({ "uscita" => "x.mp4", "storia" => true, "scene" => long }, "in una storia un video dura al massimo 60 s")
    refused({ "uscita" => "x.mp4", "storia" => "sì", "scene" => [ scene ] }, "«storia»")
    refused({ "uscita" => "x.mp4", "scene" => Array.new(20) { scene("durata" => 15) } + [ { "video" => LOGO.sub(".png", ".mp4"), "durata" => 700 } ] },
            /massimo è 15 minuti|scene|File non trovato/)
    assert_equal 300, Assistant::Video.timeout(60)
    assert_equal 1800, Assistant::Video.timeout(600)
    refused({ "uscita" => "x.mp4", "scene" => [ scene("transizione" => { "tipo" => "fade", "durata" => 2 }), scene ] },
            "più corta")
    refused({ "uscita" => "x.mp4", "scene" => [ scene("video" => LOGO) ] }, "uno solo dei due")
  end

  test "ricetta non valida" do
    error = assert_raises(Assistant::Video::Error) { Assistant::Video.new(recipe("{ non è json")) }
    assert_match "JSON", error.message
  end

  test "monta davvero il video e ne estrae i fotogrammi" do
    skip "ffmpeg non installato" unless system("which ffmpeg > /dev/null 2>&1")

    v = Assistant::Video.new(recipe({ "uscita" => "vero.mp4", "formato" => "quadrato", "sfondo" => "#FFE8C2",
                                      "scene" => [ scene("durata" => 1, "movimento" => "zoom-avanti", "transizione" => "fade"),
                                                   scene("durata" => 1, "adattamento" => "contieni") ] }))
    assert_equal @outbox.join("vero.mp4").to_s, v.render!
    assert @outbox.join("vero.mp4").size.positive?
    assert_empty @outbox.glob("_montaggio-*"), "il file provvisorio non resta"
    assert_match "Video creato", v.summary

    assert_match "ai secondi", Assistant::Video.contact_sheet(@outbox.join("vero.mp4").to_s, 4)
    assert @outbox.join("_fotogrammi-vero.jpg").file?
    assert_match "Fotogramma salvato", Assistant::Video.frame(@outbox.join("vero.mp4").to_s, "0,5")
    assert_raises(Assistant::Video::Error) { Assistant::Video.frame(@outbox.join("vero.mp4").to_s, 30) }
  end

  test "i fotogrammi si estraggono solo dai video della cartella di lavoro" do
    error = assert_raises(Assistant::Video::Error) { Assistant::Video.contact_sheet(LOGO) }
    assert_match "cartella di lavoro", error.message
  end

  test "musica dalla musicoteca, per numero: il file lo trova l'app" do
    audio = Rails.root.join("test/fixtures/files/brano.mp3").to_s
    Assistant::Video.music_resolver = ->(id) { { path: audio, ext: ".mp3", title: "Giornata felice" } if id == 7 }

    v = video("musica" => { "brano" => 7, "volume" => 0.5 })
    graph = v.command[v.command.index("-filter_complex") + 1]
    assert_includes v.command, "file:#{audio}"
    assert_match "loudnorm", graph
    assert_match "volume=0.5", graph

    refused({ "uscita" => "x.mp4", "musica" => { "brano" => 8 }, "scene" => [ scene ] }, "non c'è o è disattivato")
    refused({ "uscita" => "x.mp4", "musica" => { "brano" => "7; rm" }, "scene" => [ scene ] }, "numero di un brano")
    refused({ "uscita" => "x.mp4", "musica" => { "brano" => 7, "file" => audio }, "scene" => [ scene ] }, "oppure")
  ensure
    Assistant::Video.music_resolver = nil
  end

  test "senza l'app (e il suo database) la musicoteca non si usa" do
    refused({ "uscita" => "x.mp4", "musica" => { "brano" => 1 }, "scene" => [ scene ] }, "solo dall'app")
  end

  test "una traccia come file solo se allegata nella chat" do
    refused({ "uscita" => "x.mp4", "musica" => { "file" => Rails.root.join("test/fixtures/files/brano.mp3").to_s },
              "scene" => [ scene ] }, /solo file del contesto|solo tracce allegate/)
  end

  # Il volume medio (dB) di un tratto del video, letto con ffmpeg.
  def loudness(path, from, length)
    log = IO.popen([ "ffmpeg", "-v", "info", "-nostdin", "-ss", from.to_s, "-t", length.to_s, "-i", path.to_s,
                     "-af", "volumedetect", "-vn", "-f", "null", "-" ], err: [ :child, :out ], &:read)
    log[/mean_volume: (-?[\d.]+) dB/, 1]&.to_f || -120.0
  end

  test "uno spezzone può tenere il suo audio: silenzio nelle foto, voce nello spezzone, dissolvenze allineate" do
    clip = SampleVideos.make(@outbox.join("coro.mp4"), kbps: 1000).to_s
    v = Assistant::Video.new(recipe({ "uscita" => "voci.mp4", "dissolvenza_finale" => 0,
                                      "scene" => [ scene("durata" => 2, "transizione" => "taglio"),
                                                   { "video" => clip, "durata" => 2, "audio" => true, "volume" => 0.8,
                                                     "transizione" => { "tipo" => "fade", "durata" => 0.5 } },
                                                   scene("durata" => 2) ] }))
    graph = v.command[v.command.index("-filter_complex") + 1]
    assert_match "acrossfade=d=0.5", graph
    assert_match "concat=n=2:v=0:a=1", graph
    assert_match "volume=0.8", graph
    assert_includes v.command, "[a]"
    assert_equal 5.5, v.duration

    v.render!
    out = @outbox.join("voci.mp4")
    assert_match "audio originale di 1 spezzone", v.summary
    assert_operator loudness(out, 2.3, 1), :>, -40, "nello spezzone si sente"
    assert_operator loudness(out, 0.2, 1.5), :<, -70, "sulla foto prima c'è silenzio"
  end

  test "con l'audio dello spezzone la musica si abbassa sotto le voci" do
    audio = Rails.root.join("test/fixtures/files/brano.mp3").to_s
    Assistant::Video.music_resolver = ->(_id) { { path: audio, ext: ".mp3", title: "Giornata felice" } }
    clip = SampleVideos.make(@outbox.join("coro.mp4"), kbps: 1000).to_s
    v = Assistant::Video.new(recipe({ "uscita" => "x.mp4", "musica" => { "brano" => 1 },
                                      "scene" => [ scene, { "video" => clip, "durata" => 2, "audio" => true } ] }))
    graph = v.command[v.command.index("-filter_complex") + 1]
    assert_match "sidechaincompress", graph
    assert_match "amix=inputs=2", graph
  ensure
    Assistant::Video.music_resolver = nil
  end

  test "audio degli spezzoni: solo per i video, solo se ce l'hanno; gli spezzoni possono durare fino a 60 secondi" do
    clip = SampleVideos.make(@outbox.join("coro.mp4"), kbps: 1000).to_s
    mute = @outbox.join("muto.mp4").to_s
    system("ffmpeg", "-v", "error", "-y", "-i", clip, "-an", "-c", "copy", mute, exception: true)
    refused({ "uscita" => "x.mp4", "scene" => [ scene("audio" => true) ] }, "solo per le scene con un «video»")
    refused({ "uscita" => "x.mp4", "scene" => [ { "video" => mute, "durata" => 2, "audio" => true } ] }, "non ha audio")
    refused({ "uscita" => "x.mp4", "scene" => [ { "video" => clip, "durata" => 2, "audio" => "sì" } ] }, "true per tenere")
    refused({ "uscita" => "x.mp4", "scene" => [ { "video" => clip, "durata" => 2, "volume" => 0.5 } ] }, "solo con «audio»: true")
    assert Assistant::Video.new(recipe({ "uscita" => "x.mp4", "scene" => [ { "video" => clip, "durata" => 40 } ] }))
    refused({ "uscita" => "x.mp4", "scene" => [ scene("durata" => 20) ] }, "fra 0,5 e 15")
  end
end
