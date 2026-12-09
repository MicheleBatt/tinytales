# «Proponi con Claude» dall'elenco dei post di un'organizzazione (indirizzi sotto /organizzazioni/:id).
#   POST   /proposte                   avvia Claude in background (ClaudeTask) e risponde subito
#   GET    /proposte/:token/eventi?da= gli eventi dal numero da in poi:
#                                      { type: "activity" | "status", text: }, { type: "proposal", proposal: },
#                                      { type: "rejected", text: }, { type: "done", summary:, error: }
#   POST   /proposte/:token/ferma      ferma Claude (restano le proposte arrivate)
#   POST   /proposte/:token/approva    crea come bozze le proposte tenute
#   POST   /proposte/:token/:id/approva crea subito la bozza di una sola proposta
#   DELETE /proposte/:token/:id        scarta una sola proposta, con i suoi file
#   DELETE /proposte/:token            annulla tutto: ferma Claude, cancella proposte e file
#   GET    /proposte/:token/file/:name un file di una proposta, per l'anteprima
# Claude lavora anche se la pagina si chiude: riaprendo l'elenco la finestra riprende da dove era arrivata.
class PostSuggestionsController < ApplicationController
  include OrganizationScoped

  # Nei test si sostituisce con un finto, per non lanciare Claude Code.
  cattr_accessor :runner_class, default: SuggestionRunner

  before_action :set_batch, except: :create

  def self.task_key(token) = "proposte-#{token}"

  def create
    batch = PostSuggestionBatch.find(params[:token], @organization)
    return render(json: { error: "Sessione non valida." }, status: :unprocessable_content) unless batch

    task = ClaudeTask.start(self.class.task_key(batch.token), kind: "proposte", organization_id: @organization.id,
                            label: "Claude sta proponendo post per #{@organization.name}",
                            url: organization_posts_path(@organization)) do |job|
      work(job, batch, runner_class.new(batch))
    end
    if task
      render json: { started: true, events: organization_post_suggestion_events_path(@organization, batch.token) }
    else
      render json: { error: "Claude sta già lavorando a queste proposte." }, status: :conflict
    end
  end

  def events
    task = ClaudeTask.find(self.class.task_key(@batch.token))
    return render(json: { events: [], next: 0, finished: true }) unless task

    result = task.events(params[:da])
    pending = @batch.pending_proposals.map { |p| p["id"] }
    # Le proposte già decise una per una non ricompaiono riprendendo la finestra.
    result[:events] = result[:events].filter_map do |event|
      next event unless event["type"] == "proposal"

      event.merge("proposal" => preview(@batch, event["proposal"])) if pending.include?(event["proposal"]["id"])
    end
    render json: result
  end

  def stop
    ClaudeTask.stop(self.class.task_key(@batch.token))
    head :no_content
  end

  def approve
    posts = @batch.approve!(params[:ids], user: current_user)
    flash[:notice] = case posts.size
    when 0 then "Nessuna bozza creata."
    when 1 then "Creata 1 bozza proposta da Claude: «#{posts.first.title}»."
    else "Create #{posts.size} bozze proposte da Claude."
    end
    render json: { created: posts.size, redirect: organization_posts_path(@organization) }
  rescue ActiveRecord::RecordInvalid => error
    render json: { error: "Non sono riuscito a creare le bozze: #{error.record.errors.full_messages.to_sentence}." },
           status: :unprocessable_content
  end

  def approve_one
    post = @batch.approve_one!(params[:id], user: current_user)
    return head(:not_found) unless post

    render json: { title: post.title, url: edit_organization_post_path(@organization, post) }
  rescue ActiveRecord::RecordInvalid => error
    render json: { error: "Non sono riuscito a creare la bozza: #{error.record.errors.full_messages.to_sentence}." },
           status: :unprocessable_content
  end

  def discard_one
    @batch.discard_one!(params[:id]) ? head(:no_content) : head(:not_found)
  end

  def destroy
    ClaudeTask.stop(self.class.task_key(@batch.token))
    @batch.discard!
    head :no_content
  end

  def file
    path = @batch.file(params[:name])
    path ? send_file(path, disposition: :inline) : head(:not_found)
  end

  private

  # Il lavoro di Claude, nel thread di ClaudeTask: gli eventi vanno nel registro, le proposte salvate come file
  # si importano a ogni evento (e un'ultima volta alla fine).
  def work(job, batch, runner)
    job.runner = runner
    started = Time.current
    extractor = ProposalExtractor.new
    last_line = nil
    runner.run(nil) do |event|
      case event[:type]
      when "delta"
        extractor.push(event[:text])[:lines].each { |line| last_line = line; job.emit(type: "status", text: line.truncate(160)) }
      when "done"
        ClaudeTask.app { import_proposals(job, batch) } # ultimo controllo della cartella, per non perdere niente
        extractor.finish.each { |line| last_line = line }
        error = event[:error] || ("interrotto: restano le proposte arrivate finora" if job.stopped?)
        # Le novità del contesto che Claude ha guardato in questo giro diventano il riferimento per il prossimo
        # (solo se il giro è andato a buon fine: altrimenti si ripresentano).
        ClaudeTask.app { ContextChanges.new(batch.organization).mark_seen!(started) } unless error
        job.emit(type: "done", summary: last_line, error:)
      else
        job.emit(event)
      end
      ClaudeTask.app { import_proposals(job, batch) } unless event[:type] == "done"
    end
  end

  # Solo una sessione che c'è ancora: dopo l'approvazione o l'annullamento, niente la ricrea.
  def set_batch
    token = params[:token].to_s
    @batch = PostSuggestionBatch.new(token, @organization) if token.match?(PostSuggestionBatch::TOKEN_FORMAT)
    head(:not_found) unless @batch&.exists?
  end

  # Le proposte che Claude ha salvato come file dall'ultimo controllo (l'anteprima si prepara quando si leggono).
  def import_proposals(job, batch)
    return unless batch.exists? # annullate mentre Claude lavorava

    batch.import_pending.each do |result|
      if result.is_a?(Hash)
        job.emit(type: "proposal", proposal: result)
      else
        job.emit(type: "rejected", text: "Proposta scartata: #{result}.")
      end
    end
  end

  # Quello che serve all'anteprima compatta nella finestra.
  def preview(batch, proposal)
    time = Time.zone.parse(proposal["publish_at"])
    proposal.slice("id", "title", "body", "notes", "reason").merge(
      "kind" => proposal["kind"] || "post",
      "date" => helpers.l(time, format: :short),
      "when" => helpers.days_label(time),
      "files" => proposal["files"].map do |name|
        { "url" => organization_post_suggestion_file_path(@organization, batch.token, name), "name" => name,
          "video" => name.match?(/\.(mp4|mov|m4v|webm)\z/i) }
      end
    )
  end
end
