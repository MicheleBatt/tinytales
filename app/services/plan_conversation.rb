# Alla fine di ogni risposta di Claude nella conversazione che prepara un piano editoriale:
# - la tappa: Claude chiude ogni risposta con un blocco ```tappa con il numero (1–6); l'app la salva sul piano
#   e toglie il blocco dal testo conservato;
# - la proposta: se nella cartella di lavoro c'è un piano.json nuovo o cambiato, l'app lo controlla e, se va bene,
#   lo salva sul piano al posto della proposta precedente; in fondo alla risposta aggiunge una riga con l'esito.
# Prima di ogni risposta (PlanRunner) la cartella riceve la proposta salvata come piano.json, da modificare.
#
# Durante il piano (in corso) il file serve per le modifiche: ha gli id delle caselle e quali sono bloccate; se Claude lo
# cambia, l'app controlla le modifiche (PlanRevision) e le tiene in attesa che la persona le applichi o le scarti.
#
# A piano concluso Claude scrive il bilancio finale in bilancio.md (PlanFinalReport): se va bene, l'app lo salva sul piano.
module PlanConversation
  STAGE = /```tappa[ \t]*\n\s*([1-6])\s*\n?[ \t]*```\n?/

  module_function

  def after_reply(plan, reply, outbox)
    reply = reply.to_s
    stages = reply.scan(STAGE).flatten
    reply = reply.gsub(STAGE, "").rstrip
    plan.update!(stage: stages.last.to_i) if stages.any? && plan.preparing?

    note = plan.completed? ? final_report_note(plan, outbox.join(PlanFinalReport::FILE)) : proposal_note(plan, outbox.join(PlanProposal::FILE))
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
      "calendario" => plan.slots.includes(:post).map do |slot|
        data = plan.active? ? { "id" => slot.id } : {}
        data.merge!("giorno" => slot.publish_at.to_date.iso8601, "ora" => slot.publish_at.strftime("%H:%M"), "social" => slot.platforms,
                    "formato" => slot.format, "rubrica" => slot.rubric.to_s, "idea" => slot.idea)
        data.merge!("stato" => slot.state_label.downcase, "bloccata" => PlanRevision.locked?(slot)) if plan.active?
        data
      end }
  end

  # Il file da dare a Claude prima di una risposta: in preparazione la proposta salvata, durante il piano le modifiche
  # in attesa (se ci sono) o il piano com'è. nil se non c'è niente da dare.
  def outbox_data(plan)
    if plan.active? then plan.pending_changes || file_data(plan)
    elsif plan.proposal? then file_data(plan)
    end
  end

  def proposal_note(plan, path)
    return revision_note(plan, path) if plan.active?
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

  # A piano concluso: il bilancio nuovo o cambiato si salva, se ha tutte le sezioni.
  def final_report_note(plan, path)
    unless path.file?
      return "_⚠ Il bilancio non è stato salvato: manca il file #{PlanFinalReport::FILE}._" if plan.final_report.blank?

      return
    end
    text = path.read.strip
    return if text == plan.final_report

    errors = PlanFinalReport.check(text)
    return "_⚠ Il bilancio non è stato salvato: #{errors.join(' ')}_" if errors.any?

    plan.save_final_report!(text)
    "_✓ Bilancio salvato: lo trovi nella pagina del piano e nel PDF, e sarà la memoria del prossimo piano._"
  end

  # Durante il piano: le modifiche nuove si tengono in attesa; un file uguale al piano com'è ritira quelle in attesa.
  def revision_note(plan, path)
    return unless path.file?

    data = JSON.parse(path.read) rescue nil
    return if data && data == plan.pending_changes # le stesse di prima

    revision = data ? PlanRevision.new(plan, data) : PlanRevision.read(plan, path)
    if !revision.valid?
      "_⚠ Le modifiche al piano non sono state salvate: #{revision.errors.join(' ')}_"
    elsif revision.changes.none?
      return unless plan.pending_changes

      plan.discard_changes!
      "_Le modifiche proposte prima sono state ritirate: il piano resta com'è._"
    else
      plan.propose_changes!(data)
      "_✓ Modifiche al piano proposte (#{revision.summary}): le trovi sopra, da applicare con «Applica le modifiche» o da scartare._"
    end
  end
end
