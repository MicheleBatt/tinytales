module PostsHelper
  STATUS_LABELS = { "draft" => "Bozza", "scheduled" => "Programmato", "published" => "Pubblicato" }.freeze

  # Le storie sono femminili: «Programmata», «Pubblicata».
  STORY_STATUS_LABELS = { "draft" => "Bozza", "scheduled" => "Programmata", "published" => "Pubblicata" }.freeze

  def status_label(status, story: false) = (story ? STORY_STATUS_LABELS : STATUS_LABELS).fetch(status.to_s, status.to_s)

  # Post o storia, ben riconoscibile: nell'elenco, nella pagina, nel popup del calendario.
  def kind_badge(post)
    title = post.story? ? "Una storia: immagini e video in sequenza, senza testo, visibili per 24 ore" : "Un post, con il suo testo"
    tag.span(class: "tipo tipo-#{post.kind}", title:) do
      safe_join([ tag.span("", class: "tipo-icona", "aria-hidden": true), post.kind_label ])
    end
  end

  # «il post» / «la storia», per i messaggi: the_kind(post) → «il post», capitalize: true → «Il post».
  def the_kind(post, capitalize: false)
    text = post.story? ? "la storia" : "il post"
    capitalize ? text.upcase_first : text
  end

  # Quanti file ha una storia, a parole: «3 immagini», «1 video e 2 immagini».
  def story_parts(post)
    images, videos = post.images.size, post.videos.size
    parts = [ (pluralize(videos, "video", plural: "video") if videos.positive?),
              (pluralize(images, "immagine", plural: "immagini") if images.positive?) ].compact
    parts.any? ? parts.to_sentence(two_words_connector: " e ", last_word_connector: " e ") : "nessuna immagine o video"
  end

  def status_options
    STATUS_LABELS.map { |value, label| [ label, value ] }
  end

  def publish_time(post, format: :long)
    post.publish_at ? l(post.publish_at, format: format) : "Data da definire"
  end

  def days_label(time)
    return unless time

    days = (time.to_date - Date.current).to_i
    case days
    when 0 then "oggi"
    when 1 then "domani"
    when -1 then "ieri"
    when 2.. then "fra #{days} giorni"
    else "#{-days} giorni fa"
    end
  end

  # Chi ha creato il post: un utente dell'app, oppure nessuno (pubblicato direttamente sul social e importato).
  def post_author(post)
    post.imported? || post.user.nil? ? "pubblicato direttamente su #{post.origin_label}" : "creato da #{post.user.full_name}"
  end

  # Lo stato del post, più i segni della sincronizzazione con i social: «da Facebook» o «da Instagram» per un post
  # pubblicato direttamente sul social e importato, «Eliminato dal social» per un post dell'app tornato bozza perché sul
  # social non c'è più, «Non uscito» per un programmato che l'app non ha pubblicato perché a quell'ora era spenta.
  def status_pill(post)
    main = if post.overdue? && post.scheduled?
             tag.span("Programmato, ora passata", class: "pill pill-late")
           else
             tag.span(status_label(post.status, story: post.story?), class: "pill pill-#{post.status}")
           end
    signs = []
    if post.story_expired?
      signs << tag.span("scaduta", class: "pill pill-neutra",
                        title: "Pubblicata il #{l(post.publish_at, format: :long)}: dopo 24 ore sul social non si vede più")
    end
    if post.imported?
      signs << tag.span("da #{post.origin_label}", class: "pill pill-neutra",
                        title: "Pubblicato direttamente su #{post.origin_label}: testo, data e file si aggiornano da lì")
    end
    if post.draft? && post.removed_from_social_at
      signs << tag.span("Eliminato dal social", class: "pill pill-late",
                        title: "Eliminato direttamente dal social il #{l(post.removed_from_social_at, format: :long)}: nell'app è tornato bozza")
    end
    if (missed = post.missed_publications).any?
      where = missed.map { |p| p.social_page.platform_label }.uniq.to_sentence(two_words_connector: " e ", last_word_connector: " e ")
      signs << tag.span("Non uscito su #{where}", class: "pill pill-late",
                        title: "All'ora programmata (#{l(post.publish_at, format: :long)}) l'app era spenta: su #{where} non è uscito")
    end
    safe_join([ main, *signs ], " ")
  end

  # Le piattaforme del post, per i messaggi di conferma: «sulla pagina Facebook», «dalle pagine Facebook e Instagram».
  # from: true per «dalla/dalle» (togliere), altrimenti «sulla/sulle» (pubblicare).
  def social_pages_phrase(post, from: false)
    order = SocialPage::PLATFORMS.keys
    platforms = post.social_pages.map(&:platform).uniq.sort_by { |platform| order.index(platform) || order.size }
                    .map { |platform| SocialPage::PLATFORMS.fetch(platform, platform) }
    return from ? "da nessuna pagina social" : "su nessuna pagina social" if platforms.empty?

    one = platforms.one?
    preposition = from ? (one ? "dalla" : "dalle") : (one ? "sulla" : "sulle")
    "#{preposition} #{one ? 'pagina' : 'pagine'} #{platforms.to_sentence(two_words_connector: ' e ', last_word_connector: ' e ')}"
  end

  # Programmare: chi pubblica all'ora stabilita. Facebook programma da sé i post (da 10 minuti a 30 giorni da adesso);
  # Instagram e le storie li pubblica l'app, che a quell'ora deve essere accesa.
  def schedule_window(post) = native_platforms(post).any? ? "facebook" : "app"

  def schedule_help(post)
    native = native_platforms(post)
    app = app_platforms(post)
    parts = []
    parts << "Facebook accetta da 10 minuti a 30 giorni da adesso." if native.any?
    parts << "Su #{platforms_sentence(app)} #{post.story? ? 'la' : 'lo'} pubblica l'app: a quell'ora deve essere accesa, " \
             "altrimenti non esce (e non esce in ritardo)." if app.any?
    parts.join(" ")
  end

  # Per un programmato: su quali social lo pubblicherà l'app (nil se lo fanno tutti da sé).
  def app_schedule_note(post)
    app = app_platforms(post)
    "Su #{platforms_sentence(app)} esce solo se a quell'ora l'app è accesa." if app.any?
  end

  def social_page_chip(page)
    tag.span(page.platform_label, class: "chip chip-#{page.platform}", title: page.name)
  end

  private def native_platforms(post) = scheduling_platforms(post, native: true)
  private def app_platforms(post) = scheduling_platforms(post, native: false)

  private def scheduling_platforms(post, native:)
    post.social_pages.select { |page| (SocialPublishers.native_schedule?(page, post) rescue false) == native }.map(&:platform_label).uniq
  end

  private def platforms_sentence(list) = list.to_sentence(two_words_connector: " e ", last_word_connector: " e ")

  # Gli spunti con cui si apre la chat dell'assistente, adatti a quanto il post è già pronto.
  def assistant_hints(post)
    if post.new_record? && @plan_slot
      return [ "Prepara #{@plan_slot.story? ? 'la storia' : 'il post'} di questa casella del piano: testo, grafiche o video, seguendo l'idea e la strategia",
               "Che cosa ti serve da me per preparare questa casella?" ]
    end
    return story_hints(post) if post.story?

    if post.title.blank? && post.body.blank?
      [ "Proponimi 3 idee di post per le prossime settimane, guardando calendario e avvisi della scuola ed evitando quelli già preparati",
        "Prepara un post sul prossimo appuntamento della scuola",
        "Scrivi un post che presenti la scuola alle famiglie che non la conoscono",
        "Prepara un post che ricordi le prossime chiusure del calendario scolastico" ]
    elsif post.body.blank?
      [ "Scrivi il testo del post partendo dal titolo e dalle note",
        "Proponi un titolo più chiaro",
        "Suggerisci data e ora di pubblicazione",
        "Prepara una grafica 4:5 originale per questo post, diversa da quelle degli altri post" ]
    else
      [ "Rendi il testo più breve e più caldo",
        "Controlla che date e informazioni del testo coincidano con il sito",
        "Proponi un titolo più chiaro",
        "Prepara una grafica 4:5 originale per questo post, diversa da quelle degli altri post" ]
    end
  end

  def story_hints(post)
    if post.title.blank? && post.media.none?
      [ "Proponimi 3 idee di storie per i prossimi giorni, che rinforzino i post appena pubblicati o in arrivo",
        "Prepara una storia per ricordare il prossimo appuntamento della scuola",
        "Prepara una storia di 3 immagini verticali che racconti una giornata a scuola" ]
    elsif post.media.none?
      [ "Prepara le immagini verticali della storia partendo dal titolo e dalle note",
        "Monta un video verticale breve per questa storia",
        "Suggerisci data e ora di pubblicazione" ]
    else
      [ "Controlla che le immagini della storia siano adatte al formato verticale",
        "Aggiungi un'ultima immagine con l'invito a seguire la pagina",
        "Proponi un titolo più chiaro" ]
    end
  end

  def field_error(record, attribute)
    messages = record.errors.messages_for(attribute)
    tag.span(messages.to_sentence.upcase_first, class: "errore-campo") if messages.any?
  end

  # L'indirizzo del calendario per un certo mese, tenendo i filtri attivi.
  def calendar_month_path(month)
    organization_posts_path(@organization, request.query_parameters.except("vista", "mese").merge(vista: "calendario", mese: month.strftime("%Y-%m")))
  end

  # Gli attributi di una card del calendario: il clic apre l'anteprima e, se si può spostare, il trascinamento.
  # Solo un programmato ha il messaggio del velo: una bozza non è ancora sui social, e si sposta subito.
  def calendar_event_data(post, movable:)
    data = { action: "post-preview#open", preview_url: preview_organization_post_path(@organization, post) }
    return data unless movable

    data.merge(action: "post-preview#open dragstart->calendar-move#start dragend->calendar-move#end",
               move_url: reschedule_organization_post_path(@organization, post),
               move_busy: ("Spostamento #{post.story? ? 'della storia' : 'del post'} #{social_pages_phrase(post)} in corso…" if post.scheduled?)).compact
  end

  WEEKDAYS = %w[lun mar mer gio ven sab dom].freeze

  # Gli attributi per aprire un file del post nell'anteprima a tutto schermo (controller lightbox).
  def lightbox_data(file, group: "post-media")
    { lightbox: rails_blob_path(file, disposition: "inline"), lightbox_group: group,
      lightbox_caption: file.filename.to_s, lightbox_type: file.video? ? "video" : "image",
      lightbox_download: rails_blob_path(file, disposition: "attachment") }
  end

  # I file che iniziano con PROVVISORIA_ sono segnaposto da sostituire.
  def placeholder?(attachment)
    attachment.filename.to_s.start_with?("PROVVISORIA_")
  end
end
