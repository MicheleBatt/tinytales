# Visualizzazioni, persone raggiunte, reazioni e condivisioni dei post: icone, numeri e grafici dell'andamento.
module PostStatsHelper
  STATS_LABELS = { views: "Visualizzazioni", reach: "Persone raggiunte", reactions: "Reazioni", shares: "Condivisioni" }.freeze

  # Come leggere il numero, in poche parole sempre visibili sotto il totale (pagina del post, popup, PDF).
  STATS_CAPTIONS = { shares: "anche private o poi cancellate" }.freeze

  # Spiegazioni più lunghe, nei suggerimenti al passaggio del mouse.
  STATS_NOTES = {
    shares: "Tutte le condivisioni fatte, anche quelle private o poi cancellate, secondo le statistiche di Facebook: " \
            "possono essere più di quelle che si vedono sotto il post, che dipendono da chi guarda."
  }.freeze

  # I tipi di reazione di Facebook, con la loro emoji e il nome dell'interfaccia italiana, nell'ordine di Facebook.
  REACTION_TYPES = {
    "like" => [ "👍", "Mi piace" ], "love" => [ "❤️", "Love" ], "care" => [ "🥰", "Abbraccio" ], "haha" => [ "😆", "Ahah" ],
    "wow" => [ "😮", "Wow" ], "sad" => [ "😢", "Sigh" ], "angry" => [ "😡", "Grrr" ]
  }.freeze

  # Icone disegnate a tratto, del colore del testo: un occhio per le visualizzazioni, due persone per quelle raggiunte,
  # un pollice in su per le reazioni, una freccia di inoltro per le condivisioni.
  STATS_ICONS = {
    views: '<path d="M1.5 8s2.5-4.5 6.5-4.5S14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8Z"/><circle cx="8" cy="8" r="2"/>',
    reach: '<circle cx="6" cy="5.5" r="2.25"/><path d="M1.75 13c.4-2.4 2.1-3.75 4.25-3.75S9.85 10.6 10.25 13"/>' \
           '<path d="M10.5 3.6a2.1 2.1 0 1 1 0 3.9M11.6 9.4c1.5.35 2.45 1.6 2.7 3.6"/>',
    reactions: '<path d="M4.75 7.25v6.5H2v-6.5h2.75Z"/>' \
               '<path d="M4.75 7.25 7.6 2.2c1.05 0 1.85.85 1.65 1.9l-.4 2.15h3.55c.95 0 1.6.85 1.4 1.75l-1.05 4.45c-.2.75-.85 1.3-1.65 1.3H4.75"/>',
    shares: '<path d="M9.25 2.75 14 7.25l-4.75 4.5"/><path d="M14 7.25H7.75c-3 0-5.25 2.1-5.75 5.75"/>',
    # Per le statistiche delle pagine: una persona con il più (follower), un fumetto (interazioni),
    # una casetta (visite alla pagina), tre barre (i post più visti).
    followers: '<circle cx="6.5" cy="5.25" r="2.5"/><path d="M2 13.5c.4-2.6 2.2-4 4.5-4s4.1 1.4 4.5 4"/><path d="M12.75 4.5v4M10.75 6.5h4"/>',
    engagements: '<path d="M2.25 3.25h11.5v7.5H7.5l-3 2.5v-2.5H2.25Z"/><path d="M5 6.25h6M5 8.25h3.5"/>',
    page_visits: '<path d="M2.5 7 8 2.5 13.5 7v6.5h-11Z"/><path d="M6.5 13.5V10h3v3.5"/>',
    top: '<path d="M3 13.5V8.5M8 13.5V2.5M13 13.5V6"/>'
  }.freeze

  def stats_icon(kind)
    tag.svg(STATS_ICONS.fetch(kind).html_safe, class: "icona-statistica", viewBox: "0 0 16 16", width: 14, height: 14,
            fill: "none", stroke: "currentColor", "stroke-width": 1.5, "stroke-linecap": "round", "stroke-linejoin": "round",
            "aria-hidden": true)
  end

  def stats_number(value) = TrendChart.number(value)

  # Una storia pubblicata su Facebook: Meta ne dà sempre 0 visualizzazioni e persone raggiunte (verificato l'11/12/2026),
  # quindi sotto statistiche e grafici c'è l'avviso al posto della nota sui totali.
  def facebook_story?(post) = post.story? && post.social_pages.any? { |page| page.platform == "facebook" }

  # Il grafico dell'andamento di una misura (:views, :reach, :reactions o :shares) nei giorni di lettura.
  # I giorni in cui la misura manca (reazioni e condivisioni prima del 26/11/2026) restano fuori.
  # I colori delle linee: un social per colore (blu Facebook, viola Instagram), il totale in grigio scuro.
  # Verificati per chi distingue male i colori (dataviz, 12/12/2026); identità anche dalla legenda.
  PLATFORM_COLORS = { "facebook" => "#1B5FD1", "instagram" => "#B5399F" }.freeze
  TOTAL_COLOR = "#3D4455"

  # Il grafico di una misura. Con un social solo, una linea del suo colore; con più social, il totale (con i valori
  # sopra i pallini) e una linea per social.
  def stats_chart(points, kind, width:, height:)
    total = points.filter_map { |point| (value = point.public_send(kind)) && [ point.day, value ] }
    label = STATS_LABELS.fetch(kind).downcase
    platforms = PostStats.platforms(points)
    if platforms.size < 2
      return TrendChart.new(total, label:, width:, height:, color: PLATFORM_COLORS.fetch(platforms.first, TOTAL_COLOR)).to_svg
    end

    others = platforms.map do |platform|
      { name: SocialPage::PLATFORMS.fetch(platform), color: PLATFORM_COLORS.fetch(platform, TOTAL_COLOR),
        points: points.filter_map { |point| (value = point.by_platform.dig(platform, kind)) && [ point.day, value ] } }
    end
    TrendChart.new(total, label:, width:, height:, color: TOTAL_COLOR, name: "Totale", others:).to_svg
  end

  # La legenda dei grafici di un post: c'è quando le linee sono più di una (o dice di che social è l'unica linea).
  def stats_legend(points)
    platforms = PostStats.platforms(points)
    items = platforms.size < 2 ? platforms.map { |p| [ SocialPage::PLATFORMS.fetch(p), PLATFORM_COLORS.fetch(p, TOTAL_COLOR) ] } :
                                 [ [ "Totale", TOTAL_COLOR ], *platforms.map { |p| [ SocialPage::PLATFORMS.fetch(p), PLATFORM_COLORS.fetch(p, TOTAL_COLOR) ] } ]
    return if items.empty?

    tag.ul(class: "grafici-legenda", aria: { label: "Legenda dei grafici" }) do
      safe_join(items.map { |name, color| tag.li { tag.span(class: "legenda-linea", style: "background: #{color}") + name } })
    end
  end

  # Il dettaglio delle reazioni per tipo, dalle più numerose: [[emoji, nome, numero], …].
  def reactions_breakdown(by_type)
    order = REACTION_TYPES.keys
    by_type.to_h.select { |_, count| count.to_i.positive? }
           .sort_by { |type, count| [ -count, order.index(type) || order.size ] }
           .map { |type, count| [ *REACTION_TYPES.fetch(type, [ "•", type.capitalize ]), count ] }
  end

  # L'indirizzo che aggiorna da Facebook i numeri della pagina (contesto: elenco, pagina o popup).
  def stats_refresh_url(post_ids, contesto)
    statistiche_organization_posts_path(@organization, ids: Array(post_ids).join(","), contesto:)
  end
end
