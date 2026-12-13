# Alla fine di ogni risposta di Claude nella conversazione che prepara un piano editoriale:
# - la tappa: Claude chiude ogni risposta con un blocco ```tappa con il numero (1–6); l'app la salva sul piano
#   e toglie il blocco dal testo conservato;
# - la proposta: se nella cartella di lavoro c'è un piano.json nuovo o cambiato, l'app lo controlla e, se va bene,
#   lo salva sul piano al posto della proposta precedente; in fondo alla risposta aggiunge una riga con l'esito.
# Prima di ogni risposta (PlanRunner) la cartella riceve la proposta salvata come piano.json, da modificare.
module PlanConversation
  STAGE = /```tappa[ \t]*\n\s*([1-6])\s*\n?[ \t]*```\n?/

  module_function

  def after_reply(plan, reply, outbox)
    reply = reply.to_s
    stages = reply.scan(STAGE).flatten
    reply = reply.gsub(STAGE, "").rstrip
    plan.update!(stage: stages.last.to_i) if stages.any? && plan.preparing?

    note = proposal_note(plan, outbox.join(PlanProposal::FILE))
    note ? "#{reply}\n\n#{note}" : reply
  end

  # Il piano salvato nel formato del file, per ritrovarlo nella cartella di lavoro.
  def file_data(plan)
    { "titolo" => plan.title, "inizio" => plan.starts_on&.iso8601, "fine" => plan.ends_on&.iso8601,
      "documento" => plan.document.to_s, "scelte_divergenti" => plan.deviations.to_s,
      "obiettivi" => plan.goals.includes(:social_page).map do |goal|
        { "social" => goal.social_page.platform, "misura" => goal.metric,
          "obiettivo" => goal.target.frac.zero? ? goal.target.to_i : goal.target.to_f, "motivo" => goal.rationale.to_s }
      end,
      "calendario" => plan.slots.map do |slot|
        { "giorno" => slot.publish_at.to_date.iso8601, "ora" => slot.publish_at.strftime("%H:%M"), "social" => slot.platforms,
          "formato" => slot.format, "rubrica" => slot.rubric.to_s, "idea" => slot.idea }
      end }
  end

  def proposal_note(plan, path)
    return unless path.file? && plan.preparing?

    data = JSON.parse(path.read) rescue nil
    return if data && plan.proposal? && data == file_data(plan) # la stessa di prima: niente di nuovo

    proposal = data ? PlanProposal.new(plan, data) : PlanProposal.read(plan, path)
    if proposal.valid?
      proposal.apply!
      "_✓ Proposta di piano salvata: la trovi sopra la chat, pronta da approvare con «Approva e avvia»._"
    else
      "_⚠ La proposta di piano non è stata salvata: #{proposal.errors.join(' ')}_"
    end
  end
end
