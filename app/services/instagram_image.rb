require "open3"

# Prepara un'immagine del post per Instagram, senza toccare il file dell'app.
#
# Instagram accetta solo JPEG, larghi da 320 a 1440 pixel, e nel feed solo proporzioni fra 4:5 (verticale) e 1,91:1
# (orizzontale); in un carosello taglia tutte le immagini sulla proporzione della prima. Le storie sono 9:16.
# Un'immagine fuori proporzione non si taglia: si porta alla proporzione ammessa più vicina aggiungendo ai lati
# delle fasce con l'immagine stessa ingrandita e sfocata (scelta di Michele del 10/12/2026), così niente va perso.
class InstagramImage
  class Error < StandardError; end

  FEED_RATIOS = (4.0 / 5)..1.91
  STORY_RATIO = 9.0 / 16
  MAX_WIDTH = 1440
  MIN_WIDTH = 320
  STORY_WIDTH = 1080
  # Sotto l'1% di differenza la proporzione va già bene: niente fasce di un pixel.
  TOLERANCE = 0.01
  QUALITY = 92

  # Larghezza e altezza dell'immagine, già raddrizzata secondo l'EXIF.
  def self.dimensions(path)
    output, status = Open3.capture2("convert", path.to_s, "-auto-orient", "-format", "%w %h", "info:")
    raise Error, "l'immagine non si legge" unless status.success?

    output.split.map(&:to_i)
  end

  # La proporzione del feed più vicina a quella dell'immagine (larghezza / altezza).
  def self.feed_ratio(width, height) = (width.to_f / height).clamp(FEED_RATIOS.min, FEED_RATIOS.max)

  # Scrive in target il JPEG per Instagram. ratio: la proporzione voluta (nil: quella del feed più vicina).
  # Restituisce [larghezza, altezza] del risultato.
  def self.prepare!(source, target, ratio: nil, story: false)
    width, height = dimensions(source)
    ratio = STORY_RATIO if story
    ratio ||= feed_ratio(width, height)
    own = width.to_f / height

    canvas_w, canvas_h = if (own - ratio).abs / ratio <= TOLERANCE
                           [ width, height ]
                         elsif own < ratio # troppo alta: fasce ai lati
                           [ (height * ratio).round, height ]
                         else # troppo larga: fasce sopra e sotto
                           [ width, (width / ratio).round ]
                         end
    # Le storie sempre larghe 1080; nel feed entro 320–1440 pixel.
    scale = if story then STORY_WIDTH.to_f / canvas_w
            elsif canvas_w > MAX_WIDTH then MAX_WIDTH.to_f / canvas_w
            elsif canvas_w < MIN_WIDTH then MIN_WIDTH.to_f / canvas_w
            else 1.0
            end
    canvas_w = (canvas_w * scale).round
    canvas_h = (canvas_h * scale).round

    size = "#{canvas_w}x#{canvas_h}"
    run("convert", source.to_s, "-auto-orient", "-background", "white", "-alpha", "remove", "-alpha", "off",
        "-colorspace", "sRGB",
        "(", "-clone", "0", "-resize", "#{size}^", "-gravity", "center", "-extent", size, "-blur", "0x40",
        "-modulate", "100,85", ")",
        "(", "-clone", "0", "-resize", size, ")",
        "-delete", "0", "-gravity", "center", "-compose", "over", "-composite",
        "-strip", "-sampling-factor", "4:2:0", "-quality", QUALITY.to_s, "jpg:#{target}")
    [ canvas_w, canvas_h ]
  end

  def self.run(*command)
    _output, errors, status = Open3.capture3(*command)
    raise Error, "preparazione dell'immagine non riuscita (#{errors.lines.first.to_s.strip})" unless status.success?
  end
end
