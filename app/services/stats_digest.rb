# Le statistiche di un'organizzazione in testo semplice, per Claude (bin/assistant statistiche): i numeri che l'app
# ha già letto dai social, con le avvertenze su quelli inaffidabili. Serve a fare diagnosi e obiettivi su dati veri.
#
# - Per ogni pagina social: i follower oggi e qualche settimana fa, poi una riga per settimana (ultimi 12 mesi al
#   massimo) con follower, visualizzazioni, persone raggiunte, interazioni e visite alla pagina.
# - Per ogni contenuto pubblicato: giorno e ora, tipo e formato su quel social, e i totali all'ultima lettura
#   (visualizzazioni, persone raggiunte, reazioni, condivisioni), con i giorni passati dalla pubblicazione.
#
# Solo lettura, e nessun dato personale: niente nomi di chi reagisce o commenta (l'app non li salva).
class StatsDigest
  WEEKS = 52
  # Quante settimane fa confrontare i follower.
  FOLLOWERS_AGO = [ 1, 4, 12 ].freeze
  NONE = "—"

  def initialize(organization, today: Date.current)
    @organization = organization
    @today = today
  end

  def to_s
    [ heading, warnings, *@organization.social_pages.by_name.map { |page| page_section(page) }, contents_section ].join("\n\n") + "\n"
  end

  private

  def heading
    "# Statistiche di «#{@organization.name}», lette dall'app (oggi è #{I18n.l(@today, format: :long)})"
  end

  def warnings
    <<~TXT.strip
      ## Avvertenze sui dati (leggile prima di trarre conclusioni)
      - Storie di Facebook: Facebook dà sempre 0 visualizzazioni e 0 persone raggiunte, anche su Business Suite.
        Quei due numeri NON sono misurabili e non vanno usati né come prova né come obiettivo; reazioni e condivisioni sì.
      - Reazioni e condivisioni dei post mancano (—) nelle letture salvate prima del 26/11/2026.
      - I totali di un contenuto sono quelli dell'ultima lettura: i contenuti pubblicati da pochi giorni hanno avuto
        meno tempo per crescere. Guarda la colonna «giorni».
      - Una persona che vede lo stesso contenuto su due social conta due volte.
      - Le settimane della pagina vanno da un giorno al settimo successivo; «persone raggiunte» della settimana le conta
        il social (non è la somma dei giorni). — vuol dire che il social non ha dato il numero.
    TXT
  end

  def page_section(page)
    stats = PageStats.new(page, period: "365")
    title = "## Pagina #{page.platform_label}: #{page.name}#{' (non abilitata alla pubblicazione)' unless page.connected?}"
    return "#{title}\nNessuna statistica della pagina letta finora." unless stats.data?

    rows = stats.rows(per_week: true).last(WEEKS).map do |row|
      day = row[:day]
      [ "#{I18n.l(day - 6, format: '%-d/%m/%Y')}–#{I18n.l(day, format: '%-d/%m/%Y')}", *row.values_at(:followers, :views, :reach, :engagements, :page_visits) ]
    end

    [ title, "Follower: #{followers_line(stats)}", "Una riga per settimana (dati della pagina, non solo dei contenuti):",
      table([ "settimana", "follower a fine settimana", "visualizzazioni", "persone raggiunte", "interazioni", "visite alla pagina" ], rows) ].join("\n")
  end

  def followers_line(stats)
    series = stats.followers.to_h
    return NONE if series.empty?

    now_day, now = series.max_by(&:first)
    ago = FOLLOWERS_AGO.filter_map do |weeks|
      day = now_day - weeks * 7
      value = series.select { |d, _| d <= day }.max_by(&:first)&.last
      "#{value} #{weeks == 1 ? 'una settimana' : "#{weeks} settimane"} fa" if value
    end
    "#{now} il #{I18n.l(now_day, format: '%-d/%m/%Y')}#{" (#{ago.join(', ')})" if ago.any?}"
  end

  def contents_section
    posts = @organization.posts.published.includes(publications: :social_page, media_attachments: :blob).order(:publish_at).to_a
    return "## Contenuti pubblicati\nNessun contenuto pubblicato finora." if posts.empty?

    latest = PublicationMetric.where(publication_id: posts.flat_map(&:publications).map(&:id))
                              .select("DISTINCT ON (publication_id) *").order(:publication_id, measured_on: :desc).index_by(&:publication_id)
    rows = posts.flat_map do |post|
      post.publications.select(&:on_social?).map do |publication|
        metric = latest[publication.id]
        at = post.publish_at
        [ post.id, at ? I18n.l(at, format: "%a %-d/%m/%Y %H:%M") : NONE, publication.social_page.platform_label,
          format_label(post, publication), at ? (@today - at.to_date).to_i : NONE, post.title.truncate(70),
          metric&.total_views, metric&.total_reach, metric&.total_reactions, metric&.total_shares ]
      end
    end

    [ "## Contenuti pubblicati (#{posts.size}), dal più vecchio",
      "Totali all'ultima lettura, per social. Il testo completo e i file di un contenuto: `bin/assistant post ID`.",
      table([ "id", "pubblicato", "social", "formato", "giorni", "titolo", "visualizzazioni", "persone raggiunte", "reazioni", "condivisioni" ], rows) ].join("\n")
  end

  # Il formato come lo vede chi segue la pagina: storia, reel, video, carosello, album, foto, solo testo.
  def format_label(post, publication)
    images = post.media_attachments.count(&:image?)
    videos = post.media_attachments.count(&:video?)
    media = [ ("#{images} foto" if images.positive?), ("#{videos} video" if videos.positive?) ].compact.join(" + ")
    kind = if post.story? then "storia"
    elsif publication.remote_kind == "reel" || (publication.instagram? && videos == 1 && images.zero?) then "reel"
    elsif publication.remote_kind == "carousel" || (publication.instagram? && images + videos > 1) then "carosello"
    elsif videos.positive? then "video"
    elsif images > 1 then "album"
    elsif images == 1 then "foto"
    else "solo testo"
    end
    media.present? && kind != "solo testo" ? "#{kind} (#{media})" : kind
  end

  def table(header, rows)
    lines = [ header, header.map { "---" }, *rows.map { |row| row.map { |value| value.nil? ? NONE : value.to_s.tr("|", "/") } } ]
    lines.map { |cells| "| #{cells.join(' | ')} |" }.join("\n")
  end
end
