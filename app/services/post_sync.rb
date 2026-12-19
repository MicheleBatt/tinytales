# Tiene allineati un post dell'app e le sue copie sulle pagine social.
#
# - publish! e schedule! creano il post su ogni pagina e solo dopo cambiano lo stato;
#   se una pagina rifiuta, quelle già fatte vengono annullate e il post resta bozza.
# - update! riporta sui social le modifiche di un post programmato o pubblicato.
# - reschedule! cambia la data di una bozza o di un programmato; se un social rifiuta, tutto torna alla data di prima.
# - unpublish! e destroy! tolgono il post dai social; il primo lo tiene come bozza, il secondo lo cancella.
#   Su un programmato, unpublish! annulla la programmazione.
#
# La programmazione: Facebook programma da sé i post; quello che il social non programma (Instagram, le storie)
# schedule! lo controlla soltanto (check! del publisher) e lo lascia in attesa: all'ora stabilita lo pubblica l'app
# (SocialScheduler, con publish_due!). Se allora l'app era spenta non si pubblica in ritardo: mark_missed! lo segna,
# e la persona decide (publish_missed! per un post già uscito sugli altri social, o di nuovo Pubblica / Programma).
#
# Ogni metodo restituisce gli avvisi da mostrare (array di stringhe) oppure solleva PostSync::Error.
class PostSync
  class Error < StandardError; end

  NOT_LINKED = "non risulta collegato a un post sul social (forse era stato pubblicato a mano)"

  attr_reader :post

  def initialize(post, now: Time.current)
    @post = post
    @now = now
  end

  def publish!
    ensure_transition!(post.publishable?(@now), "Si può pubblicare solo una bozza.")
    post.validate!
    create_everywhere(:publish)
    post.publish!(@now)
    []
  end

  def schedule!
    ensure_transition!(post.schedulable?(@now), "Per programmare #{post.story? ? 'la storia' : 'il post'} scegli una data di pubblicazione nel futuro.")
    post.validate!
    create_everywhere(:schedule)
    post.schedule!(@now)
    []
  end

  # Gli errori non bloccano: la modifica è già salvata nell'app, e resta segnata da riprovare.
  def update!
    return [] if post.draft?

    publications.flat_map do |publication|
      next pending_update(publication) unless publication.on_social?

      result = publisher_for(publication).update(publication, post, now: @now)
      publication.record_result!(result, post, now: @now)
      result.warnings.map { |w| "#{publication.social_page.name}: #{w}" }
    rescue SocialPublishers::PublishError => error
      publication.update!(sync_error: error.message)
      [ "#{publication.social_page.name}: la modifica è salvata qui ma non sul social. #{error.message}" ]
    end
  end

  # Una nuova data. Una bozza non è sui social: cambia solo nell'app. Un programmato si sposta anche dove è già
  # programmato; al contrario di update!, qui un rifiuto annulla tutto: un post che nell'app ha una data e su Facebook
  # un'altra uscirebbe nel giorno sbagliato. La data nuova si salva per prima, così intanto SocialScheduler non
  # pubblica all'ora vecchia.
  def reschedule!(time)
    previous = nil
    post.with_lock do
      ensure_transition!(post.movable?(@now), "Si possono spostare solo le bozze e i programmati non ancora usciti.")
      ensure_transition!(post.draft? || time > @now, "L'ora di pubblicazione (#{time.strftime('%H.%M')}) oggi è già passata: " \
                                                     "scegli un altro giorno, oppure cambia l'ora con «Modifica».")
      previous = post.publish_at
      post.update!(publish_at: time)
    end
    return [] if post.draft?

    move_everywhere(previous)
  end

  def unpublish!
    ensure_transition!(post.published? || post.scheduled?, "Si può spubblicare solo un post pubblicato o programmato.")
    warnings = remove_everywhere
    post.unpublish!
    warnings
  end

  def destroy!
    warnings = remove_everywhere
    post.destroy!
    warnings
  end

  # SocialScheduler, all'ora stabilita: pubblica le pubblicazioni in attesa dell'app. Un errore resta segnato
  # sulla pubblicazione (si riprova al giro dopo, finché si è in tempo); le altre vanno avanti.
  def publish_due!(due)
    due.each do |publication|
      result = publisher_for(publication).publish(post, now: @now)
      publication.record_result!(result, post, now: @now)
    rescue SocialPublishers::PublishError => error
      publication.update!(sync_error: error.message)
    end
  end

  # SocialScheduler: l'ora è passata ad app spenta (o pubblicando non è riuscita). Non si pubblica in ritardo: le
  # pubblicazioni restano segnate come mancate. Se il post non è uscito da nessuna parte torna bozza, con la sua data;
  # se è uscito su un altro social (Facebook programma da sé) diventa pubblicato, con la pagina mancante da decidere.
  def mark_missed!(due)
    due.each do |publication|
      reason = "Non è uscito all'ora programmata (#{I18n.l(post.publish_at, format: :long)}): " \
               "#{publication.sync_error.presence || "in quel momento l'app era spenta"}."
      publication.update!(missed_at: @now, sync_error: reason)
    end
    if post.publications.reload.none?(&:on_social?)
      post.update_columns(status: "draft", updated_at: @now)
    else
      Post.promote_due_scheduled!(@now)
    end
  end

  # «Pubblica ora» per le pagine mancate di un post già uscito sugli altri social.
  def publish_missed!
    missed = post.publications.includes(:social_page).select(&:missed?)
    ensure_transition!(post.published? && missed.any?, "Non ci sono pagine in cui il post sia rimasto da pubblicare.")
    missed.each do |publication|
      result = publisher_for(publication).publish(post, now: @now)
      publication.record_result!(result, post, now: @now)
    rescue SocialPublishers::PublishError => error
      publication.update!(sync_error: error.message)
      raise Error, "#{publication.social_page.name}: #{error.message}"
    end
    []
  end

  private

  def publications
    post.publications.includes(:social_page).order(:id)
  end

  def publisher_for(publication)
    SocialPublishers.for(publication.social_page)
  end

  # Programmato su un social che non programma da sé: all'ora stabilita lo pubblica l'app.
  def app_scheduled?(publication) = !SocialPublishers.native_schedule?(publication.social_page, post)

  # Una pubblicazione che sul social non c'è: in attesa dell'app (si ricontrolla che allora potrà uscire),
  # mancata (lo dice già la pagina del post), o scollegata.
  def pending_update(publication)
    if post.scheduled? && app_scheduled?(publication)
      publisher_for(publication).check!(post)
      publication.update!(sync_error: nil) if publication.sync_error
      []
    elsif publication.missed?
      []
    else
      [ "#{publication.social_page.name}: #{NOT_LINKED}, quindi la modifica vale solo qui." ]
    end
  rescue SocialPublishers::PublishError => error
    publication.update!(sync_error: error.message)
    [ "#{publication.social_page.name}: così all'ora stabilita non potrà uscire. #{error.message}" ]
  end

  def ensure_transition!(allowed, message)
    raise Error, message unless allowed
  end

  def create_everywhere(action)
    list = publications.to_a
    raise Error, "#{post.story? ? 'La storia' : 'Il post'} non ha nessuna pagina social: sceglila con «Modifica»." if list.empty?

    # Quello che all'ora stabilita pubblicherà l'app si controlla per primo, così un problema ferma tutto prima che
    # qualcosa sia programmato sui social; poi resta in attesa (senza errori né segni di pubblicazione mancata).
    if action == :schedule
      waiting, list = list.partition { |publication| app_scheduled?(publication) }
      waiting.each do |publication|
        publisher_for(publication).check!(post)
      rescue SocialPublishers::PublishError => error
        publication.update!(sync_error: error.message)
        raise Error, "#{publication.social_page.name}: #{error.message}"
      end
      waiting.each { |publication| publication.update!(sync_error: nil, missed_at: nil) }
    end

    done = []
    list.each do |publication|
      result = publisher_for(publication).public_send(action, post, now: @now)
      publication.record_result!(result, post, now: @now)
      done << publication
    rescue SocialPublishers::PublishError => error
      publication.update!(sync_error: error.message)
      undo(done)
      raise Error, "#{publication.social_page.name}: #{error.message}"
    end
  end

  # Solo Facebook programma da sé, e un'organizzazione ha una sola pagina per social: si sposta al più una copia.
  def move_everywhere(previous)
    publications.flat_map do |publication|
      next pending_update(publication) unless publication.on_social?

      result = publisher_for(publication).update(publication, post, now: @now)
      publication.record_result!(result, post, now: @now)
      result.warnings.map { |w| "#{publication.social_page.name}: #{w}" }
    rescue StandardError => error
      # Facebook tiene la versione di prima finché non accetta la nuova: si riallinea l'app. update_columns, perché la
      # data di prima era valida e non deve ripassare dai controlli.
      post.update_columns(publish_at: previous, updated_at: Time.current)
      raise unless error.is_a?(SocialPublishers::PublishError)

      raise Error, "#{publication.social_page.name}: #{error.message} La data resta quella di prima."
    end
  end

  def undo(publications)
    publications.each do |publication|
      publisher_for(publication).remove(publication, now: @now)
      publication.clear_remote!
    rescue SocialPublishers::PublishError
      # Resta segnato con il suo id: si potrà togliere a mano.
    end
  end

  # Se una pagina non riesce a togliere il post, ci si ferma: meglio un post ancora visibile
  # che un post sparito dall'app ma rimasto online.
  def remove_everywhere
    publications.filter_map do |publication|
      unless publication.on_social?
        # In attesa dell'app o mancato: sul social non c'è niente da togliere.
        if publication.missed? || (post.scheduled? && app_scheduled?(publication))
          publication.update!(missed_at: nil, sync_error: nil)
          next
        end
        next "#{publication.social_page.name}: #{NOT_LINKED}. Se è ancora online, toglilo dal social a mano."
      end

      publisher_for(publication).remove(publication, now: @now)
      publication.clear_remote!
      nil
    rescue SocialPublishers::PublishError => error
      publication.update!(sync_error: error.message)
      raise Error, "#{publication.social_page.name}: non è stato possibile togliere il post. #{error.message}"
    end
  end
end
