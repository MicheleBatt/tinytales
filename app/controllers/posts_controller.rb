class PostsController < ApplicationController
  include OrganizationScoped
  self.read_only_actions = %i[index show preview report pdf export stats import_social]

  SEARCH_FIELDS = %i[title_or_body_or_notes_cont status_eq kind_eq social_pages_id_eq origin_kind with_media
                     publish_at_gteq publish_at_lteq notes_present s].freeze
  ORIGIN_FILTERS = { "app" => "creati nell'app", "social" => "pubblicati direttamente sui social" }.freeze
  MEDIA_FILTER_LABELS = { "any" => "con immagini o video", "image" => "con almeno un'immagine",
                          "video" => "con almeno un video", "none" => "senza immagini né video" }.freeze

  before_action :promote_due_scheduled, only: %i[index show preview report pdf stats]
  before_action :set_post, only: %i[show preview pdf edit update destroy publish schedule unpublish reschedule resync publish_missed]
  before_action :set_social_pages, only: %i[index new create edit update]
  before_action :set_assistant, only: %i[new create edit update]

  def index
    @posts = filtered_posts

    @view = chosen_view
    prepare_calendar if @view == "calendario"
    prepare_stats unless @view == "calendario"
    @counts = @organization.posts.group(:status).count
    @next_post = @organization.posts.scheduled.where(publish_at: Time.current..).order(:publish_at).first
    @suggestions_resume = suggestions_to_resume
  end

  def show
    @stats_points = PostStats.series([ @post.id ])[@post.id] || []
  end

  # Visualizzazioni e persone raggiunte aggiornate dai social, chieste dal browser appena la pagina è sullo schermo
  # (controller stats-refresh): la pagina si apre subito con i numeri salvati, poi questi li sostituiscono.
  # ids: i post; contesto: «elenco» (i numeri delle righe), «pagina» o «popup» (numeri e grafici di un post).
  def stats
    ids = params[:ids].to_s.split(",").map(&:to_i).uniq.first(500)
    posts = @organization.posts.where(id: ids).includes(publications: :social_page).to_a
    PostMetrics.refresh(posts.flat_map(&:publications))

    if %w[pagina popup].include?(params[:contesto])
      post = posts.first or return head(:no_content)
      points = PostStats.series([ post.id ])[post.id] || []
      render turbo_stream: [
        turbo_stream.replace("statistiche-#{post.id}", partial: "posts/statistiche", locals: { post:, points: }),
        turbo_stream.replace("grafici-#{post.id}", partial: "posts/grafici", locals: { post:, points:, contesto: params[:contesto] })
      ]
    else
      totals = PostStats.latest(posts.map(&:id))
      render turbo_stream: posts.map { |post|
        turbo_stream.replace("metriche-#{post.id}", partial: "posts/metriche_elenco", locals: { post:, totals: totals[post.id] })
      }
    end
  end

  # I post pubblicati o programmati direttamente sulle pagine social, portati nell'app (SocialImport), chiesti dal
  # browser dopo aver aperto l'elenco (stats-refresh): se qualcosa è cambiato, la pagina si ricarica e lo dice.
  def import_social
    summary = SocialImport.refresh(@organization)
    return head(:no_content) unless summary.changed?

    flash[:notice] = sync_notice(summary)
    render turbo_stream: turbo_stream.refresh(request_id: nil)
  end

  # Il report in PDF dei post, con gli stessi filtri dell'elenco. Lo prepara Chrome: qualche secondo.
  # Prima porta nell'app i post pubblicati direttamente sui social e aggiorna le statistiche, aspettando i social.
  def report
    SocialImport.refresh(@organization)
    posts = filtered_posts.includes(publications: :social_page)
    PostMetrics.refresh(posts.flat_map(&:publications))
    report = PostsReport.new(posts, organization: @organization, filters: filters_summary)
    send_data report.to_pdf, type: "application/pdf", disposition: "attachment", filename: report.filename
  rescue PostsReport::Error => error
    render json: { error: error.message }, status: :internal_server_error
  end

  # «Esporta PDF» nella pagina di un post o di una storia: la sua scheda, la stessa pagina che ha nel report,
  # con le statistiche aggiornate dai social se è pubblicato.
  def pdf
    PostMetrics.refresh(@post.publications) if @post.published?
    report = PostsReport.new([ @post ], organization: @organization, single: true)
    send_data report.to_pdf, type: "application/pdf", disposition: "attachment", filename: report.filename
  rescue PostsReport::Error => error
    render json: { error: error.message }, status: :internal_server_error
  end

  # «⤓ Esporta ZIP» dall'elenco: l'archivio completo dei post filtrati, nell'ordine dell'elenco, da reimportare con «⤒ Importa».
  # Contiene file, pagine social con le statistiche e le chat con Claude con i loro file (PostsArchive).
  def export
    posts = filtered_posts.includes(:user, assistant_conversation: :messages)
    sort = @q.sorts.map { |sort| "#{sort.name} #{sort.dir}" }.join(", ")
    # Con i video l'archivio pesa anche più di un GB: si scrive su disco e si manda a pezzi (send_file), senza tenerlo
    # in memoria. Non si può cancellare prima che sia partito: lo fa l'esportazione successiva, passata un'ora.
    # L'ora si misura con l'orologio vero del computer, non con Time.current (che nei test è spostato indietro e
    # lasciava lì gli archivi per sempre).
    folder = Rails.root.join("tmp", Rails.env.test? ? "archivi-test" : "archivi").tap(&:mkpath)
    an_hour_ago = Process.clock_gettime(Process::CLOCK_REALTIME) - 3600
    folder.glob("*.zip").each { |old| old.delete if old.mtime.to_f < an_hour_ago }
    path = folder.join("#{SecureRandom.uuid}.zip")
    PostsArchive::Exporter.new(posts, organization: @organization, filters: filters_summary, sort:).write(path)
    send_file path, type: "application/zip", disposition: "attachment",
                    filename: "archivio-post-#{@organization.name.parameterize}-#{Date.current.iso8601}.zip"
  rescue StandardError
    FileUtils.rm_f(path) if path
    raise
  end

  # «⤒ Importa» dall'elenco: ricrea i post di un archivio fatto da «Esporta ZIP», con file, statistiche e chat.
  def import
    upload = params[:archivio]
    unless upload.respond_to?(:path) && File.extname(upload.original_filename.to_s).casecmp?(".zip")
      return redirect_to(organization_posts_path(@organization), alert: "Scegli un archivio .zip esportato da TinyTales.", status: :see_other)
    end

    result = PostsArchive::Importer.new(upload.path, organization: @organization, user: current_user).run
    created = { 0 => "Nessun post importato", 1 => "1 post importato" }.fetch(result.created, "#{result.created} post importati")
    notice = [ "#{created}.",
               ("#{result.skipped == 1 ? '1 post era già presente ed è stato saltato' : "#{result.skipped} post erano già presenti e sono stati saltati"}." if result.skipped.positive?) ].compact.join(" ")
    redirect_to organization_posts_path(@organization), notice:, flash: { warnings: result.warnings }, status: :see_other
  rescue PostsArchive::Error => error
    redirect_to organization_posts_path(@organization), alert: "Importazione non riuscita: #{error.message} Nessun post è stato creato.", status: :see_other
  end

  # L'anteprima del post nel popup della vista a calendario (solo il contenuto, senza layout).
  def preview
    points = PostStats.series([ @post.id ])[@post.id] || []
    render partial: "anteprima", locals: { post: @post, return_to: back_path, stats_points: points }
  end

  # «Nuovo post» e «Nuova storia» aprono lo stesso form: ?tipo=storia lo apre per una storia, senza il testo.
  # Da una casella del piano editoriale in corso (?casella=ID) il form parte già compilato con tipo, titolo, data,
  # social e idea della casella, e il post al salvataggio si collega alla casella.
  def new
    # Un post nuovo esce di solito su tutte le pagine collegate (Facebook e, se c'è, Instagram): le proponiamo già selezionate.
    @post = @organization.posts.new(kind: params[:tipo] == "storia" ? "story" : "post",
                                    social_pages: @social_pages.select(&:connected?))
    @plan_slot = open_plan_slot(params[:casella])
    fill_from_slot(@post, @plan_slot) if @plan_slot
  end

  # Ogni post nasce bozza: lo stato si cambia solo con i pulsanti della pagina del post.
  # Post o storia si sceglie qui, una volta per tutte (post[kind]): dopo non si cambia più.
  def create
    @post = @organization.posts.new(post_params.merge(kind: chosen_kind, status: :draft, user: current_user))
    @plan_slot = open_plan_slot(params[:plan_slot_id])
    @plan_slot = nil if @plan_slot && @plan_slot.kind != @post.kind

    if @post.save
      @organization.assistant_conversations.where(token: params[:assistant_token].to_s, post_id: nil).update_all(post_id: @post.id)
      @plan_slot&.update!(post: @post)
      redirect_to [ @organization, @post ], notice: @post.story? ? "Storia creata." : "Post creato.", status: :see_other
    else
      discard_media_changes
      render :new, status: :unprocessable_content
    end
  end

  def edit
  end

  # I file del post arrivano come elenco completo: gli id firmati di quelli da tenere,
  # seguiti dai nuovi caricamenti. Quelli non più elencati vengono tolti.
  # Se il post è già sui social, la modifica viene riportata anche lì.
  def update
    return update_imported if @post.imported?

    if @post.update(post_params)
      warnings = PostSync.new(@post).update!
      # Una storia già pubblicata non si modifica sul social: le modifiche restano nell'app.
      notice = @post.draft? || @post.story? ? "Modifiche salvate." : "Modifiche salvate anche sui social."
      notice = "Modifiche salvate." if warnings.any?
      redirect_to [ @organization, @post ], notice:, flash: { warnings: }, status: :see_other
    else
      discard_media_changes
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    return refuse_imported if @post.imported?

    warnings = PostSync.new(@post).destroy!
    notice = @post.story? ? "Storia «#{@post.title}» eliminata, anche dai social." : "Post «#{@post.title}» eliminato, anche dai social."
    redirect_to back_path || organization_posts_path(@organization), notice:, flash: { warnings: }, status: :see_other
  rescue PostSync::Error => error
    fail_with("#{@post.story? ? 'La storia non è stata eliminata' : 'Il post non è stato eliminato'}. #{error.message}", title: "Eliminazione non riuscita")
  end

  def publish
    notice = @post.story? ? "Storia pubblicata sui social: resterà visibile per 24 ore." : "Post pubblicato sui social."
    sync(notice:, failure: "Pubblicazione non riuscita") { |s| s.publish! }
  end

  # Dalla finestra di conferma può arrivare una nuova data (publish_at): vale per i social e per l'app.
  # Viene salvata solo se la programmazione riesce; se un social rifiuta, resta quella di prima.
  def schedule
    if params[:publish_at].present?
      time = Time.zone.parse(params[:publish_at].to_s) rescue nil
      return fail_with("La data scelta non è valida.", title: "Programmazione non riuscita") unless time

      @post.publish_at = time
    end
    notice = "#{@post.story? ? 'Storia programmata' : 'Post programmato'} sui social per #{I18n.l(@post.publish_at, format: :long)}."
    if @post.publications.any? { |p| !SocialPublishers.native_schedule?(p.social_page, @post) rescue false }
      notice += " Su #{app_scheduled_platforms(@post)} #{@post.story? ? 'la' : 'lo'} pubblica l'app: a quell'ora tienila accesa."
    end
    sync(notice:, failure: "Programmazione non riuscita") { |s| s.schedule! }
  end

  # Dal calendario: il post trascinato su un altro giorno (giorno=AAAA-MM-GG), da oggi in poi; l'ora resta la stessa
  # (una bozza senza data prende Post::DEFAULT_TIME).
  # Un programmato si sposta anche sui social; se un social rifiuta, resta alla data di prima.
  def reschedule
    return refuse_imported if @post.imported?

    failure = "Spostamento non riuscito"
    day = (Date.iso8601(params[:giorno].to_s) rescue nil)
    return fail_with("Il giorno scelto non è valido.", title: failure) unless day
    return fail_with("Non si può spostare in un giorno passato.", title: failure) if day < Date.current

    time = @post.publish_at_on(day)
    notice = "#{@post.kind_label} «#{@post.title}» spostat#{@post.story? ? 'a' : 'o'} a #{I18n.l(time, format: :long)}" \
             "#{', anche sui social' if @post.scheduled?}."
    notice += " L'ora è quella predefinita: se serve, cambiala con «Modifica»." unless @post.publish_at
    notice += " Quell'ora però è già passata: prima di programmare cambiala." if @post.draft? && time <= Time.current
    sync(notice:, failure:) { |s| s.reschedule!(time) }
  end

  # Le pagine dove un programmato non è uscito perché l'app era spenta: si pubblica adesso, su richiesta.
  def publish_missed
    return refuse_imported if @post.imported?

    pages = @post.missed_publications.map { |p| p.social_page.platform_label }.uniq.to_sentence(last_word_connector: " e ")
    sync(notice: "#{@post.kind_label} pubblicat#{@post.story? ? 'a' : 'o'} adesso anche su #{pages}.", failure: "Pubblicazione non riuscita") { |s| s.publish_missed! }
  end

  def unpublish
    return refuse_imported if @post.imported?

    if @post.scheduled?
      sync(notice: "Programmazione annullata: nell'app il post è di nuovo una bozza.", failure: "Annullamento della programmazione non riuscito") { |s| s.unpublish! }
    else
      notice = @post.story? ? "Storia tolta dai social: nell'app è di nuovo una bozza." : "Post tolto dai social: nell'app è di nuovo una bozza."
      sync(notice:, failure: "Rimozione dai social non riuscita") { |s| s.unpublish! }
    end
  end

  # Riprova a riportare sui social l'ultima versione del post, dopo un errore.
  def resync
    return refuse_imported if @post.imported?

    warnings = PostSync.new(@post).update!
    if warnings.empty?
      redirect_to [ @organization, @post ], notice: "#{@post.kind_label} sincronizzat#{@post.story? ? 'a' : 'o'} con i social.", status: :see_other
    else
      redirect_to [ @organization, @post ], flash: { warnings: }, status: :see_other
    end
  end

  private

  # Il giro di «Proponi con Claude» da riprendere nella finestra: in corso, o finito ma con le proposte
  # ancora da approvare o annullare (chi ha lasciato la pagina le ritrova).
  def suggestions_to_resume
    return unless can?(:edit_content, @organization)

    task = ClaudeTask.latest("proposte", @organization.id) do |t|
      token = t.key.delete_prefix("proposte-")
      token.match?(PostSuggestionBatch::TOKEN_FORMAT) && PostSuggestionBatch.new(token, @organization).exists?
    end
    task&.key&.delete_prefix("proposte-")
  end

  VIEWS = %w[lista griglia calendario].freeze

  # I post secondo i filtri Ransack dell'elenco (gli stessi per la pagina e per il report).
  def filtered_posts
    @q = @organization.posts.ransack(search_params)
    @q.sorts = [ "publish_at desc", "id desc" ] if @q.sorts.empty?
    @q.result(distinct: true).includes(:social_pages, { publications: :social_page }, media_attachments: :blob)
  end

  # I filtri attivi detti a parole, per il frontespizio del report.
  def filters_summary
    q = params.fetch(:q, {}).permit(*SEARCH_FIELDS)
    page = @organization.social_pages.find_by(id: q[:social_pages_id_eq]) if q[:social_pages_id_eq].present?
    day = ->(value) { (I18n.l(Date.iso8601(value.to_s), format: :long) rescue nil) }
    [ ("testo che contiene «#{q[:title_or_body_or_notes_cont].strip}»" if q[:title_or_body_or_notes_cont].present?),
      ("stato: #{helpers.status_label(q[:status_eq]).downcase}" if PostsHelper::STATUS_LABELS.key?(q[:status_eq])),
      ({ "post" => "solo post", "story" => "solo storie" }[q[:kind_eq]]),
      ("pagina: #{page.platform_label} (#{page.name})" if page),
      ("solo post #{ORIGIN_FILTERS[q[:origin_kind]]}" if ORIGIN_FILTERS.key?(q[:origin_kind])),
      ("solo post #{MEDIA_FILTER_LABELS[q[:with_media]]}" if MEDIA_FILTER_LABELS.key?(q[:with_media])),
      ("dal #{day.(q[:publish_at_gteq])}" if day.(q[:publish_at_gteq])),
      ("al #{day.(q[:publish_at_lteq])}" if day.(q[:publish_at_lteq])),
      ("solo post con note" if q[:notes_present] == "1") ].compact
  end

  # Lista (predefinita), griglia o calendario. La scelta arriva con ?vista= (icone) e resta in un cookie;
  # tra lista e griglia si passa anche senza ricaricare, e allora il cookie lo scrive il browser.
  def chosen_view
    if VIEWS.include?(params[:vista])
      cookies[:vista_post] = { value: params[:vista], expires: 1.year, same_site: :lax }
      params[:vista]
    else
      VIEWS.include?(cookies[:vista_post]) ? cookies[:vista_post] : "lista"
    end
  end

  # Il mese da mostrare (?mese=AAAA-MM, altrimenti quello corrente), a settimane da lunedì a domenica,
  # con i post già filtrati raggruppati per giorno. Quelli senza data a parte.
  def prepare_calendar
    @month = (Date.strptime(params[:mese].to_s, "%Y-%m") rescue nil) || Date.current.beginning_of_month
    first_day = @month.beginning_of_week(:monday)
    last_day = @month.end_of_month.end_of_week(:monday)
    @calendar_days = (first_day..last_day).to_a
    @calendar_posts = @posts.reorder(:publish_at, :id)
                            .where(publish_at: first_day.in_time_zone.beginning_of_day..last_day.in_time_zone.end_of_day)
                            .group_by { |post| post.publish_at.to_date }
    @undated_posts = @posts.reorder(:id).where(publish_at: nil)
    @month_count = @calendar_posts.select { |day, _| day.month == @month.month }.values.sum(&:size)
  end

  # Lista e griglia: i numeri salvati di ogni post, e quali post vanno aggiornati dai social dopo il caricamento.
  def prepare_stats
    ids = @posts.map(&:id)
    @stats = PostStats.latest(ids)
    @stats_ids = PostMetrics.readable.where(post_id: ids).distinct.pluck(:post_id)
  end

  def sync(notice:, failure: "L'azione non è riuscita")
    warnings = yield PostSync.new(@post)
    redirect_to back_path || [ @organization, @post ], notice:, flash: { warnings: }, status: :see_other
  rescue PostSync::Error => error
    fail_with(error.message, title: failure)
  rescue ActiveRecord::RecordInvalid => error
    fail_with("#{@post.story? ? 'La storia non è completa' : 'Il post non è completo'}: #{error.record.errors.full_messages.to_sentence}.", title: failure)
  end

  # Un'azione non riuscita. Dalla pagina del post: la solita striscia d'avviso.
  # Dal popup del calendario (return_to): si torna al calendario e l'errore compare in una finestra a sé.
  def fail_with(message, title:)
    if (back = back_path)
      redirect_to back, flash: { errore_popup: { "titolo" => title, "messaggio" => message, "post" => organization_post_path(@organization, @post),
                                                 "post_titolo" => @post.title } }, status: :see_other
    else
      redirect_to [ @organization, @post ], alert: message, status: :see_other
    end
  end

  # Dove tornare dopo un'azione lanciata dal popup del calendario: solo l'elenco dei post dell'organizzazione.
  def back_path
    path = params[:return_to].to_s
    path if path.match?(%r{\A#{Regexp.escape(organization_posts_path(@organization))}(\?[^\s]*)?\z})
  end

  def promote_due_scheduled
    Post.promote_due_scheduled!
  end

  # I social su cui all'ora stabilita il post lo pubblica l'app: «Instagram», «Facebook e Instagram».
  def app_scheduled_platforms(post)
    post.publications.reject { |p| SocialPublishers.native_schedule?(p.social_page, post) rescue true }
        .map { |p| p.social_page.platform_label }.uniq.to_sentence(two_words_connector: " e ", last_word_connector: " e ")
  end

  # Se il salvataggio non va a buon fine, i file appena scelti non sono stati caricati:
  # la pagina torna a mostrare quelli salvati, e i nuovi vanno riselezionati.
  def discard_media_changes
    @media_discarded = @post.attachment_changes.delete("media").present?
    @post.media_attachments.reset
  end

  def set_post
    @post = @organization.posts.includes(:user, :social_pages, publications: :social_page, media_attachments: :blob).find(params[:id])
  end

  # Nell'elenco si filtra per tutte le pagine; nel form si scelgono solo quelle abilitate alla pubblicazione.
  def set_social_pages
    @social_pages = @organization.social_pages.by_name
    @social_pages = @social_pages.select(&:connected?) unless action_name == "index"
  end

  # La chat dell'assistente: quella del post, oppure una nuova riconosciuta dal suo token.
  def set_assistant
    conversation = @post&.assistant_conversation ||
                   @organization.assistant_conversations.find_by(token: params[:assistant_token].to_s, post_id: nil)
    @assistant_token = conversation&.token || SecureRandom.uuid
    @assistant_messages = conversation ? conversation.messages.to_a : []
  end

  # Un post pubblicato direttamente sul social: nell'app si cambiano solo titolo e note, e il social non si tocca.
  def update_imported
    if @post.update(params.expect(post: %i[title notes]))
      redirect_to [ @organization, @post ], notice: "Titolo e note salvati.", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  def refuse_imported
    redirect_to [ @organization, @post ], status: :see_other,
                alert: "Questo post è stato pubblicato direttamente su #{@post.origin_label}: si modifica o si elimina da lì, " \
                       "e l'app si aggiorna da sola."
  end

  def sync_notice(summary)
    parts = []
    parts << (summary.created == 1 ? "1 post nuovo" : "#{summary.created} post nuovi") if summary.created.positive?
    parts << (summary.updated == 1 ? "1 post aggiornato" : "#{summary.updated} post aggiornati") if summary.updated.positive?
    parts << (summary.removed == 1 ? "1 post eliminato" : "#{summary.removed} post eliminati") if summary.removed.positive?
    if summary.reverted.positive?
      parts << (summary.reverted == 1 ? "1 post tornato bozza perché eliminato" : "#{summary.reverted} post tornati bozza perché eliminati")
    end
    "Sincronizzazione con le pagine social: #{parts.to_sentence}."
  end

  # Post o storia, dal campo nascosto del form di creazione (post[kind]). Nient'altro che questi due valori.
  # Una casella ancora senza post del piano in corso dell'organizzazione.
  def open_plan_slot(id)
    return if id.blank?

    plan = @organization.editorial_plans.find_by(status: "active")
    plan&.slots&.find_by(id:, post_id: nil)
  end

  def fill_from_slot(post, slot)
    post.kind = slot.kind
    post.title = slot.post_title
    post.publish_at = slot.publish_at if slot.publish_at > Time.current
    post.social_pages = @social_pages.select { |page| page.connected? && slot.platforms.include?(page.platform) }
    post.notes = "Dal piano editoriale «#{slot.editorial_plan.title}»#{", rubrica «#{slot.rubric}»" if slot.rubric}:\n#{slot.idea}"
  end

  def chosen_kind
    params.dig(:post, :kind).to_s == "story" ? "story" : "post"
  end

  # Le pagine social di un post già uscito o programmato non si cambiano dal form:
  # toglierne una vorrebbe dire cancellare prima il post da lì.
  # Si scelgono solo fra quelle abilitate dell'organizzazione; l'organizzazione del post non arriva mai dal form.
  def post_params
    permitted = params.expect(post: [ :title, :body, :publish_at, :notes, social_page_ids: [], media: [], new_media: {} ])
    permitted = with_new_media(permitted)
    if permitted.key?(:social_page_ids)
      chosen = permitted[:social_page_ids].compact_blank.map(&:to_s)
      permitted[:social_page_ids] = @organization.publishing_pages.select { |page| chosen.include?(page.id.to_s) }.map(&:id)
    end
    @post&.persisted? && !@post.draft? ? permitted.except(:social_page_ids) : permitted
  end

  # I file nuovi arrivano a parte (post[new_media][codice]); nell'elenco ordinato post[media][] al loro posto
  # c'è «nuovo:codice». Li rimettiamo lì, così l'ordine scelto nella pagina vale anche per loro.
  # Un segnaposto senza file (o un file senza segnaposto) si scarta.
  def with_new_media(permitted)
    uploads = permitted.delete(:new_media)&.to_h || {}
    return permitted unless permitted.key?(:media)

    permitted[:media] = Array(permitted[:media]).filter_map do |entry|
      entry.is_a?(String) && entry.start_with?("nuovo:") ? uploads[entry.delete_prefix("nuovo:")] : entry
    end
    permitted
  end

  # Il filtro "fino al" arriva come giorno: va incluso tutto quel giorno.
  def search_params
    query = params.fetch(:q, {}).permit(*SEARCH_FIELDS).to_h
    if query["publish_at_lteq"].present?
      day = Date.iso8601(query["publish_at_lteq"]) rescue nil
      day ? query["publish_at_lteq"] = day.in_time_zone.end_of_day : query.delete("publish_at_lteq")
    end
    query.delete("notes_present") unless query["notes_present"] == "1"
    query.delete("origin_kind") unless ORIGIN_FILTERS.key?(query["origin_kind"])
    query.delete("with_media") unless MEDIA_FILTER_LABELS.key?(query["with_media"])
    query.delete("kind_eq") unless Post::KINDS.key?(query["kind_eq"])
    query
  end
end
