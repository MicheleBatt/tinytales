# Claude Code per la conversazione guidata che prepara un piano editoriale: stesso motore e stessi permessi della chat
# dei post (legge contesto e app; scrive solo nella cartella di lavoro; statistiche e post in sola lettura con
# bin/assistant), con istruzioni proprie (lib/assistant/piano.md) e, a ogni messaggio, lo stato del piano.
# Come per tutte le chat, Claude non riceve nessuna memoria: conosce l'organizzazione solo da ciò che vive nell'app.
class PlanRunner < AssistantRunner
  INSTRUCTIONS = Rails.root.join("lib/assistant/piano.md")
  TIMEOUT = 30.minutes
  # Dei piani precedenti si dà il bilancio intero dei più recenti (gli altri: solo le lezioni).
  FULL_REPORTS = 2

  def command
    super.tap { |cmd| cmd[cmd.index("--max-turns") + 1] = "120" }
  end

  def plan = @conversation.editorial_plan

  # Prima di rispondere, la proposta già salvata torna nella cartella di lavoro come piano.json: Claude la modifica
  # invece di riscriverla da capo (vedi PlanConversation).
  def run(message, attachments: [], &)
    data = PlanConversation.outbox_data(plan)
    @conversation.outbox.join(PlanProposal::FILE).write(JSON.pretty_generate(data)) if data
    @conversation.outbox.join(PlanFinalReport::FILE).write(plan.final_report) if plan.completed? && plan.final_report.present?
    super
  end

  def system_prompt = format(INSTRUCTIONS.read, **prompt_values, measures: measures_section, formats: formats_section,
                                                review_every: EditorialPlan::REVIEW_EVERY)

  # Le nove misure, con la chiave da usare nel file del piano e come si leggono.
  def measures_section
    EditorialPlanGoal::METRICS.map { |key, (label, reading)| "- `#{key}`: #{label}, #{reading}" }.join("\n") + "\n\n" + <<~TXT.strip
      Come si confrontano: i follower all'ultimo giorno letto del periodo; le misure della pagina come media al giorno;
      quelle dei contenuti come media per contenuto pubblicato nel periodo (totali all'ultima lettura di ciascuno; le storie
      di Facebook restano fuori da visualizzazioni e persone raggiunte, perché Facebook le dà sempre a 0). Il punto di
      partenza è la stessa misura nel periodo di pari durata che finisce il giorno prima dell'inizio, salvata all'avvio.
    TXT
  end

  def prompt(message, attachments = [], history: nil)
    <<~TXT
      [Oggi]
      #{I18n.l(Date.current, format: :long)}

      [Stato del piano]
      #{plan_state}

      [Misure utilizzabili, social per social]
      #{usable_measures}

      [Piani precedenti di «#{organization.name}»]
      #{previous_plans}
      #{attachments_section(attachments)}
      #{internet_section}
      #{history}
      [Messaggio]
      #{message}
    TXT
  end

  private

  def plan_state
    return active_plan_state if plan.active?
    return completed_plan_state if plan.completed?

    lines = [ "Tappa attuale: #{plan.stage} (#{EditorialPlan::STAGES.fetch(plan.stage).first})." ]
    if plan.proposal?
      lines << "C'è già una tua proposta salvata nell'app: «#{plan.title}», dal #{plan.starts_on} al #{plan.ends_on}."
      plan.goals.includes(:social_page).each do |goal|
        lines << "- #{goal.social_page.platform}: #{goal.metric} → #{goal.target.to_s('F').sub(/\.0\z/, '')}"
      end
      lines << "Calendario: #{plan.slots.size} caselle, dal #{plan.slots.first.publish_at.to_date} al #{plan.slots.last.publish_at.to_date}."
      lines << "La trovi per intero in #{@conversation.outbox.join(PlanProposal::FILE)}: per cambiarla modifica quel file " \
               "e ricontrollalo. L'app tiene sempre l'ultima versione valida."
    else
      lines << "Nessuna proposta di piano salvata finora."
    end
    lines.join("\n")
  end

  # Durante il piano: a che punto è, gli obiettivi con l'andamento, il calendario con lo stato di ogni casella,
  # le revisioni già fatte e le modifiche in attesa.
  def active_plan_state
    today = Date.current
    lines = [ "Il piano «#{plan.title}» è IN CORSO dal #{plan.starts_on} al #{plan.ends_on} (#{plan.duration_days} giorni): " \
              "#{plan.measured_period ? "oggi è il giorno #{plan.days_elapsed} di #{plan.duration_days}" : "non è ancora iniziato"}. " \
              "Segui le istruzioni in «Durante il piano: le revisioni»." ]
    lines.push("", "Obiettivi (partenza → obiettivo; valore finora, sui giorni trascorsi):")
    plan.goals.includes(:social_page).each do |goal|
      now = goal.current(today)
      progress = goal.progress(now)
      lines << "- #{goal.social_page.platform} #{goal.metric}: #{value(goal.baseline)} → #{value(goal.target)}; finora #{value(now)}" \
               "#{" (#{(progress * 100).round}% della strada)" if progress}#{' — RAGGIUNTO' if goal.reached?(now)}"
    end
    lines.push("", "Calendario (id · giorno e ora · social · formato · rubrica · idea → stato, post collegato):")
    plan.slots.includes(:post).each do |slot|
      post = slot.post ? ", post #{slot.post.id} «#{slot.post.title}»" : ""
      lines << "- id #{slot.id} · #{slot.describe} → #{slot.state_label.downcase}#{post}#{' [bloccata]' if PlanRevision.locked?(slot)}"
    end
    reviews = plan.reviews.where.not(status: "running").to_a
    lines.push("", "Revisioni già fatte: " + (reviews.any? ? reviews.map { |r| "#{r.created_at.to_date} (#{r.trigger_label}, giorni #{r.covered_from}–#{r.covered_to}#{', non riuscita' if r.failed?})" }.join("; ") : "nessuna") + ".")
    if plan.pending_changes?
      lines << "Ci sono modifiche che hai proposto il #{plan.pending_changes_at.to_date} e che la persona non ha ancora applicato né scartato: " \
               "sono già nel file qui sotto. Correggile, oppure rimetti il piano com'è per ritirarle."
    end
    lines << "Il piano per intero, con gli id delle caselle, è in #{@conversation.outbox.join(PlanProposal::FILE)}: per proporre " \
             "modifiche cambia quel file e ricontrollalo con #{ASSISTANT_BIN} piano. Le applica la persona."
    lines.join("\n")
  end

  # A piano concluso, per il bilancio: i risultati di ogni obiettivo, il calendario con i numeri di ogni contenuto
  # pubblicato, le revisioni fatte.
  def completed_plan_state
    lines = [ "Il piano «#{plan.title}» è CONCLUSO: era dal #{plan.starts_on} al #{plan.ends_on} (#{plan.duration_days} giorni). " \
              "Segui le istruzioni in «Alla fine del piano: il bilancio»." ]
    lines.push("", "Obiettivi (partenza → obiettivo; risultato a fine piano):")
    plan.goals.includes(:social_page).each do |goal|
      lines << "- #{goal.social_page.platform} #{goal.metric}: #{value(goal.baseline)} → #{value(goal.target)}; " \
               "risultato #{value(goal.final)}#{goal.final.nil? ? ' (non misurabile)' : (goal.reached?(goal.final) ? ' — RAGGIUNTO' : ' — non raggiunto')}"
    end
    lines.push("", "Calendario (id · giorno e ora · social · formato · rubrica · idea → stato, post collegato; numeri all'ultima lettura):")
    numbers = PlanReport.content_numbers(plan)
    plan.slots.includes(:post).each do |slot|
      post = slot.post ? ", post #{slot.post.id} «#{slot.post.title}»" : ""
      figures = numbers[slot.post_id]&.map { |platform, n| "#{platform}: #{n.compact.map { |k, v| "#{v} #{k}" }.join(', ')}" }&.join("; ")
      lines << "- id #{slot.id} · #{slot.describe} → #{slot.state_label.downcase}#{post}#{" [#{figures}]" if figures.present?}"
    end
    reviews = plan.reviews.reject(&:final?).reject(&:running?)
    lines.push("", "Revisioni fatte durante il piano: " + (reviews.any? ? reviews.map { |r| "#{r.created_at.to_date} (#{r.trigger_label}#{', non riuscita' if r.failed?})" }.join("; ") : "nessuna") + ".")
    lines.push("", "La strategia del piano (il documento approvato, con le modifiche applicate durante il piano):", plan.document.to_s.strip)
    lines.push("", "Le scelte che si sono discostate dalla tua raccomandazione:", plan.deviations.presence&.strip || "nessuna.")
    lines << ""
    lines << (plan.final_report.present? ? "C'è già un bilancio salvato: è in #{@conversation.outbox.join(PlanFinalReport::FILE)}. Aggiornalo lì." :
                                           "Il bilancio va scritto in #{@conversation.outbox.join(PlanFinalReport::FILE)}.")
    lines.join("\n")
  end

  def formats_section
    EditorialPlanSlot::FORMATS.map { |key, (_, _, meaning)| "  - `#{key}`: #{meaning};" }.join("\n").sub(/;\z/, ".")
  end

  def usable_measures
    organization.social_pages.by_name.map do |page|
      usable, missing = EditorialPlanGoal::METRICS.keys.partition { |metric| PlanMeasure.available?(page, metric) }
      "- #{page.platform} («#{page.name}», #{page.connected? ? 'abilitata alla pubblicazione' : 'non abilitata alla pubblicazione'}): " \
        "#{usable.join(', ')}#{"; non misurabili: #{missing.join(', ')}" if missing.any?}"
    end.join("\n").presence || "Nessuna pagina social: senza pagine non si può fare un piano."
  end

  def previous_plans
    plans = organization.editorial_plans.closed.newest_first.includes(:slots, goals: :social_page).limit(5)
    return "Nessuno." if plans.empty?

    plans.to_a.each_with_index.map do |previous, position|
      head = "- «#{previous.title}» (#{previous.status_label.downcase}#{", dal #{previous.starts_on} al #{previous.ends_on}" if previous.period})"
      goals = previous.goals.map do |goal|
        "  - #{goal.social_page.platform} #{goal.metric}: partenza #{value(goal.baseline)}, obiettivo #{value(goal.target)}, " \
          "risultato #{value(goal.final)}"
      end
      slots = previous.slots.includes(:post).group_by(&:state).transform_values(&:size)
      calendar = "  - calendario: #{previous.slots.size} caselle" +
                 (slots.any? ? " (#{slots.map { |state, n| "#{EditorialPlanSlot::STATES.fetch(state).downcase} #{n}" }.join(', ')})" : "")
      [ head, *goals, calendar, *final_report_lines(previous, position) ].join("\n")
    end.join("\n")
  end

  # La memoria dei piani precedenti: il bilancio intero dei più recenti, le sole lezioni degli altri.
  def final_report_lines(previous, position)
    return [] if previous.final_report.blank?

    if position < FULL_REPORTS
      [ "  - il bilancio di Claude:", previous.final_report.gsub(/^/, "    ") ]
    elsif (lessons = PlanFinalReport.lessons(previous.final_report))
      [ "  - le lezioni del bilancio:", lessons.gsub(/^/, "    ") ]
    else
      []
    end
  end

  # Un numero per Claude: 57, 12.5, — (le misure arrivano come interi, decimali o BigDecimal).
  def value(number) = number.nil? ? "—" : number.to_d.to_s("F").sub(/\.0\z/, "")
end
