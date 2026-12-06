# La «galleria» per Claude (bin/assistant galleria): le immagini e 4 fotogrammi dei video degli ultimi post
# dell'organizzazione in un foglio solo, con data, titolo e «Idea grafica» presa dalle note. Così, prima di disegnare
# una grafica o montare un video, Claude vede in una lettura sola che cosa è già stato fatto e sceglie un'idea diversa.
#
# I post sono quelli con gli allegati più recenti (le ultime cose create, anche bozze lontane nel tempo):
# sono quelle da cui un'idea nuova deve distinguersi. Di ogni post si mostra il primo file.
class VisualGallery
  class Error < StandardError; end

  MAX = 12
  FONT = FacebookMedia::FONT
  SHEET = "_galleria.jpg"
  # La riga delle note che descrive l'idea visiva del post (la scrive Claude quando propone il file).
  IDEA = /^\s*Idea grafica:\s*(.+?)\s*$/i
  # La riga con il linguaggio scelto per un video (vedi lib/assistant/linguaggi_video.md).
  LANGUAGE = /^\s*Linguaggio video:\s*(.+?)\s*$/i
  IMAGE_FORMATS = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp", "image/gif" => "gif",
                    "image/heic" => "heic", "image/heif" => "heic" }.freeze

  def initialize(organization)
    @organization = organization
  end

  # Salva il foglio nella cartella di lavoro e restituisce il messaggio per Claude, con la legenda numerata.
  def sheet!(dir)
    outbox = FacebookMedia.outbox!(dir)
  rescue FacebookMedia::Error => e
    raise Error, e.message.sub("Si scarica", "La galleria si salva")
  else
    posts = recent_posts
    return "Nessun post dell'organizzazione ha ancora immagini o video: hai campo libero." if posts.empty?

    # Nella cartella di lavoro, non in /tmp: nelle chat ImageMagick può scrivere solo lì.
    Dir.mktmpdir("_galleria-", outbox) do |tmp|
      labels = posts.each_with_index.flat_map do |post, i|
        thumb = thumbnail(post.ordered_media.first, File.join(tmp, "#{i + 1}.jpg"))
        [ "-label", "#{i + 1} · post #{post.id}", thumb ]
      end
      target = File.join(outbox, SHEET)
      run([ "montage", "-font", FONT, "-pointsize", "15", *labels, "-tile", "4x", "-geometry", "270x338>+8+8",
            "-background", "white", "jpg:#{target}" ])
      "Galleria salvata in #{target} (guardala con Read): i #{posts.size} post con le immagini o i video più recenti, " \
        "dal più nuovo.\n#{legend(posts)}\n" \
        "Per una grafica scegli un'idea visiva diversa da tutte queste: composizione, metafora, tecnica, posizione del logo. " \
          "Per un video la galleria serve a sapere che cosa è già stato fatto: scegli il linguaggio più adatto al post, " \
          "anche se è lo stesso di un video recente."
    end
  end

  private

  def recent_posts
    ids = @organization.posts.joins(:media_attachments).group("posts.id")
                       .order(Arel.sql("MAX(active_storage_attachments.created_at) DESC")).limit(MAX).pluck(:id)
    posts = @organization.posts.where(id: ids).with_attached_media.index_by(&:id)
    ids.map { |id| posts[id] }
  end

  def legend(posts)
    posts.each_with_index.map do |post, i|
      file = post.ordered_media.first
      date = post.publish_at ? I18n.l(post.publish_at.to_date, format: "%-d %b %Y") : "senza data"
      idea = post.notes.to_s[IDEA, 1]
      language = post.notes.to_s[LANGUAGE, 1]
      "#{i + 1}. post #{post.id} · #{date} · #{post.title} · #{file.video? ? 'video (4 fotogrammi)' : 'immagine'} «#{file.filename}»" \
        "#{" · linguaggio: #{language}" if language}#{" · idea: #{idea}" if idea}"
    end.join("\n")
  end

  # Una miniatura: l'immagine stessa, o per un video il suo primo fotogramma (la copertina che si vede sui social).
  def thumbnail(file, target)
    path = ActiveStorage::Blob.service.path_for(file.key)
    unless file.video?
      # Il formato lo dice l'app (i file di Active Storage non hanno estensione), mai indovinato da ImageMagick.
      format = IMAGE_FORMATS[file.content_type]
      return format ? "#{format}:#{path}[0]" : placeholder(target, file.content_type)
    end

    video_frames(path, file, target)
  end

  # Per un video, 4 fotogrammi a intervalli regolari in un riquadro 2×2 (da sinistra a destra, dall'alto in basso):
  # si vede la sua struttura, non solo la copertina (che nei video vecchi può essere nera).
  def video_frames(path, file, target)
    ext = ".#{file.filename.extension.presence&.downcase || 'mp4'}"
    ext = ".mp4" unless Assistant::Video::VIDEOS.key?(ext)
    input = Assistant::Video.input_args(path, ext)
    length, = Open3.capture2e(Assistant::Video::FFPROBE, "-v", "error", *input[0..-3], "-show_entries", "format=duration",
                              "-of", "default=nw=1:nk=1", input.last)
    step = Float(length.strip, exception: false).to_f / 4
    return placeholder(target, "durata illeggibile") unless step.positive?

    out, status = Open3.capture2e(Assistant::Video::FFMPEG, "-hide_banner", "-loglevel", "error", "-nostdin", "-y", *input,
                                  "-vf", "tpad=stop_mode=clone:stop_duration=1,fps=1/#{format('%.3f', step)}:" \
                                         "start_time=#{format('%.3f', step / 2)},scale=240:-2,tile=2x2:padding=4:color=white",
                                  "-frames:v", "1", "-q:v", "3", "-f", "image2", "-update", "1", "file:#{target}")
    status.success? && File.exist?(target) ? target : placeholder(target, out)
  rescue Errno::ENOENT
    placeholder(target, "ffmpeg non è installato")
  end

  # Se il fotogramma non si legge, al suo posto un riquadro grigio: la galleria resta utile per gli altri.
  def placeholder(target, _reason)
    run([ "convert", "-size", "270x338", "xc:#dddddd", "jpg:#{target}" ])
    target
  end

  def run(cmd)
    output, status = Open3.capture2e(*cmd)
    raise Error, "Non sono riuscito a comporre la galleria: #{output.lines.last(3).join.strip}" unless status.success?
  rescue Errno::ENOENT
    raise Error, "ImageMagick non è installato."
  end
end
