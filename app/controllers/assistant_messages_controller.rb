# La chat con l'assistente. Claude lavora in background (ClaudeTask), staccato dalla richiesta:
#   POST /assistente/messaggi             riceve il messaggio (con eventuali file allegati), avvia Claude e risponde subito
#   GET  /assistente/:token/eventi?da=    gli eventi della risposta dal numero da in poi:
#                                         { type: "delta", text: }, { type: "activity", text: }, { type: "done", error: }
#   POST /assistente/:token/ferma         ferma Claude
# Se la pagina si chiude Claude finisce la risposta e la salva nella chat; riaprendo il post, la chat la mostra
# (o riprende a seguirla, se Claude sta ancora lavorando).
class AssistantMessagesController < ApplicationController
  include OrganizationScoped

  # Nei test si sostituisce con un finto, per non lanciare Claude Code.
  cattr_accessor :runner_class, default: AssistantRunner

  def self.task_key(token) = "chat-#{token}"

  def create
    message = params[:message].to_s.strip
    uploads = Array(params[:files]).select { |file| file.respond_to?(:original_filename) }

    if message.blank? && uploads.empty?
      render json: { error: "Scrivi un messaggio o allega un file." }, status: :unprocessable_content
    elsif uploads.size > AssistantConversation::MAX_UPLOADS
      render json: { error: "Si possono allegare al massimo #{AssistantConversation::MAX_UPLOADS} file per messaggio." },
             status: :unprocessable_content
    elsif ClaudeTask.live?(self.class.task_key(params[:token].to_s))
      # Prima di toccare la cartella di lavoro, che Claude sta usando.
      render json: { error: "Claude sta ancora rispondendo al messaggio precedente: aspetta che finisca." }, status: :conflict
    else
      conversation = find_conversation
      known = conversation.prepare_outbox! # i file già salvati della chat, per Claude
      attachments = store_uploads(conversation, uploads)
      start_reply(conversation, message.presence || "Ti allego questi file.", attachments, known)
    end
  rescue AssistantConversation::UploadError => error
    conversation&.clear_outbox!
    render json: { error: error.message }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid
    render json: { error: "Questa chat appartiene a un'altra organizzazione." }, status: :unprocessable_content
  end

  def events
    conversation = @organization.assistant_conversations.find_by(token: params[:token].to_s)
    task = conversation && ClaudeTask.find(self.class.task_key(conversation.token))
    render json: task ? task.events(params[:da]) : { events: [], next: 0, finished: true }
  end

  def stop
    conversation = @organization.assistant_conversations.find_by(token: params[:token].to_s)
    ClaudeTask.stop(self.class.task_key(conversation.token)) if conversation
    head :no_content
  end

  private

  # Tutti o nessuno: se un file non va bene, quelli già salvati vengono tolti.
  def store_uploads(conversation, uploads)
    stored = []
    uploads.each { |upload| stored << conversation.store_upload(upload) }
    stored
  rescue AssistantConversation::UploadError
    stored.each { |attachment| conversation.outbox.join(attachment["name"]).delete }
    raise
  end

  def start_reply(conversation, message, attachments, known)
    user_message = conversation.messages.create!(role: "user", content: message, attachments:)
    # Gli allegati restano nella cartella di lavoro per Claude, e si salvano sul messaggio della persona.
    attachments.each do |attachment|
      path = conversation.outbox.join(attachment["name"])
      path.open { |io| user_message.files.attach(io:, filename: attachment["name"], content_type: Marcel::MimeType.for(path)) }
      known[attachment["name"]] = Digest::MD5.file(path).base64digest
    end

    # Internet solo per questo messaggio, e solo se la persona l'ha acceso.
    runner = runner_class.new(conversation, form_state: form_state, internet: params[:internet] == "1")
    post = conversation.post
    task = ClaudeTask.start(self.class.task_key(conversation.token),
                            kind: "chat", organization_id: @organization.id,
                            label: post ? "Claude sta rispondendo nella chat di «#{post.title}»" :
                                          "Claude sta rispondendo nella chat di #{form_state['kind'] == 'story' ? 'una nuova storia' : 'un nuovo post'}",
                            url: post && edit_organization_post_path(@organization, post)) do |job|
      reply_work(job, conversation, runner, message, attachments, known)
    end
    if task
      render json: { started: true, events: organization_assistant_events_path(@organization, conversation.token) }
    else
      render json: { error: "Claude sta ancora rispondendo al messaggio precedente: aspetta che finisca." }, status: :conflict
    end
  end

  # La risposta, nel thread di ClaudeTask. La fine si annuncia solo dopo aver salvato la risposta e i suoi file,
  # così chi la riceve trova già tutto al suo posto.
  def reply_work(job, conversation, runner, message, attachments, known)
    job.runner = runner
    reply = +""
    done = nil
    runner.run(message, attachments:) do |event|
      if event[:type] == "done"
        done = event
      else
        reply << event[:text] if event[:type] == "delta"
        job.emit(event)
      end
    end
  ensure
    reply << "\n\n_(risposta interrotta)_" if job.stopped? && reply.present?
    ClaudeTask.app { save_reply(conversation, reply, known) }
    job.emit(done || { type: "done", error: (job.stopped? ? nil : "Claude si è fermato prima di finire.") })
  end

  # La risposta di Claude, con le immagini nuove o modificate nella cartella di lavoro; poi la cartella si svuota.
  def save_reply(conversation, reply, known)
    message = conversation.messages.new(role: "assistant", content: reply.presence || "_(nessuna risposta)_")
    if reply.present? || conversation.outbox.children.any?
      message.save!
      conversation.collect_outbox!(message, known || {})
      message.destroy if reply.blank? && message.files.reload.none? # niente da conservare
    end
  ensure
    conversation.clear_outbox!
  end

  # La conversazione si riconosce dal token, fra quelle dell'organizzazione; per un post salvato si lega al post.
  def find_conversation
    post = @organization.posts.find_by(id: params[:post_id]) if params[:post_id].present?
    conversation = post&.assistant_conversation ||
                   @organization.assistant_conversations.find_or_create_by!(token: params.require(:token))
    conversation.update!(post:) if post && conversation.post_id.nil?
    conversation
  end

  def form_state
    JSON.parse(params[:form_state].presence || "{}")
  rescue JSON::ParserError
    {}
  end
end
