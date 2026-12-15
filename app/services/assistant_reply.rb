# Una risposta di Claude in una chat (dei post o di un piano editoriale), in background con ClaudeTask: la avvia
# la chat (AssistantMessagesController) quando la persona scrive, oppure l'app stessa per la revisione di un piano
# (PlanReviews). Il messaggio della persona (o dell'app) è già salvato; qui si lancia Claude, si inoltrano gli eventi
# alla pagina e alla fine si salva la risposta con i suoi file.
module AssistantReply
  module_function

  def task_key(token) = "chat-#{token}"

  # Restituisce il ClaudeTask, o nil se nella stessa chat Claude sta già rispondendo.
  # before: un blocco da eseguire nel thread prima di Claude (per esempio rileggere le statistiche);
  # after: riceve il messaggio di Claude salvato (o nil) e l'eventuale errore.
  def start(conversation, runner, message:, label:, url:, attachments: [], known: {}, before: nil, after: nil)
    ClaudeTask.start(task_key(conversation.token), kind: "chat", organization_id: conversation.organization_id, label:, url:) do |job|
      work(job, conversation, runner, message, attachments, known, before:, after:)
    end
  end

  # La risposta, nel thread di ClaudeTask. La fine si annuncia solo dopo aver salvato la risposta e i suoi file,
  # così chi la riceve trova già tutto al suo posto.
  def work(job, conversation, runner, message, attachments, known, before: nil, after: nil)
    job.runner = runner
    reply = +""
    done = nil
    ClaudeTask.app { before.call } if before
    runner.run(message, attachments:) do |event|
      if event[:type] == "done"
        done = event
      else
        reply << event[:text] if event[:type] == "delta"
        job.emit(event)
      end
    end
  rescue StandardError => error
    # L'errore lo registra ClaudeTask; qui serve che chi aspetta la risposta (per esempio una revisione) sappia che cos'è.
    done = { type: "done", error: "errore interno dell'app (#{error.class}: #{error.message.truncate(200)})" }
    raise
  ensure
    reply << "\n\n_(risposta interrotta)_" if job.stopped? && reply.present?
    saved = ClaudeTask.app { save(conversation, reply, known) }
    done ||= { type: "done", error: (job.stopped? ? nil : "Claude si è fermato prima di finire.") }
    ClaudeTask.app { after.call(saved, done[:error]) } if after
    job.emit(done)
  end

  # La risposta di Claude, con le immagini nuove o modificate nella cartella di lavoro; poi la cartella si svuota.
  # Nella conversazione di un piano, prima si leggono la tappa e la proposta o le modifiche (PlanConversation).
  # Restituisce il messaggio salvato, o nil.
  def save(conversation, reply, known)
    reply = PlanConversation.after_reply(conversation.editorial_plan, reply, conversation.outbox) if conversation.editorial_plan
    message = conversation.messages.new(role: "assistant", content: reply.presence || "_(nessuna risposta)_")
    return unless reply.present? || conversation.outbox.children.any?

    message.save!
    conversation.collect_outbox!(message, known || {})
    if reply.blank? && message.files.reload.none? # niente da conservare
      message.destroy
      return
    end
    message
  ensure
    conversation.clear_outbox!
  end
end
