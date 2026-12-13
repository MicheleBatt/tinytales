# Claude Code per la conversazione guidata che prepara un piano editoriale: stesso motore e stessi permessi della chat
# dei post (legge contesto e app; scrive solo nella cartella di lavoro; statistiche e post in sola lettura con
# bin/assistant), con istruzioni proprie (lib/assistant/piano.md) e, a ogni messaggio, lo stato del piano.
# Come per tutte le chat, Claude non riceve nessuna memoria: conosce l'organizzazione solo da ciò che vive nell'app.
class PlanRunner < AssistantRunner
  INSTRUCTIONS = Rails.root.join("lib/assistant/piano.md")
  TIMEOUT = 30.minutes

  def command
    super.tap { |cmd| cmd[cmd.index("--max-turns") + 1] = "120" }
  end

  def plan = @conversation.editorial_plan

  # Prima di rispondere, la proposta già salvata torna nella cartella di lavoro come piano.json: Claude la modifica
  # invece di riscriverla da capo (vedi PlanConversation).
  def run(message, attachments: [], &)
    @conversation.outbox.join(PlanProposal::FILE).write(JSON.pretty_generate(PlanConversation.file_data(plan))) if plan.proposal?
    super
  end

  def system_prompt = format(INSTRUCTIONS.read, **prompt_values, measures: measures_section, formats: formats_section)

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

    plans.map do |previous|
      head = "- «#{previous.title}» (#{previous.status_label.downcase}#{", dal #{previous.starts_on} al #{previous.ends_on}" if previous.period})"
      goals = previous.goals.map do |goal|
        "  - #{goal.social_page.platform} #{goal.metric}: partenza #{value(goal.baseline)}, obiettivo #{value(goal.target)}, " \
          "risultato #{value(goal.final)}"
      end
      slots = previous.slots.includes(:post).group_by(&:state).transform_values(&:size)
      calendar = "  - calendario: #{previous.slots.size} caselle" +
                 (slots.any? ? " (#{slots.map { |state, n| "#{EditorialPlanSlot::STATES.fetch(state).downcase} #{n}" }.join(', ')})" : "")
      [ head, *goals, calendar ].join("\n")
    end.join("\n")
  end

  def value(number) = number.nil? ? "—" : number.to_s("F").sub(/\.0\z/, "")
end
