# Le modifiche che Claude propone a un piano editoriale in corso (fase 3, decisioni di Michele del 15/12/2026): lo stesso
# file piano.json della preparazione, con gli id delle caselle che ci sono già. Durante il piano:
# - titolo, date e obiettivi restano quelli approvati (il bilancio dev'essere onesto);
# - le caselle «bloccate» (già collegate a un post, o con l'ora già passata) restano come sono;
# - le altre si possono cambiare (giorno, ora, social, formato, rubrica, idea) o togliere, e se ne aggiungono di nuove
#   (senza id);
# - il documento del piano (la strategia) e le scelte divergenti si possono riscrivere.
# Le modifiche non si applicano da sole: l'app le tiene in attesa (EditorialPlan#pending_changes) e la persona le applica
# con «Applica le modifiche» (apply!) o le scarta. All'applicazione si ricontrolla tutto: nel frattempo una casella
# potrebbe essere stata collegata a un post.
class PlanRevision < PlanProposal
  # Una casella cambiata: [casella, nuovi valori, nomi dei campi cambiati].
  Changes = Struct.new(:added, :removed, :changed, :document, :deviations) do
    def none? = added.empty? && removed.empty? && changed.empty? && !document && !deviations
    def summary
      parts = []
      parts << "#{added.size} #{added.size == 1 ? 'casella nuova' : 'caselle nuove'}" if added.any?
      parts << "#{changed.size} #{changed.size == 1 ? 'cambiata' : 'cambiate'}" if changed.any?
      parts << "#{removed.size} #{removed.size == 1 ? 'tolta' : 'tolte'}" if removed.any?
      parts << "strategia riscritta" if document
      parts << "scelte divergenti aggiornate" if deviations
      parts.empty? ? "nessuna modifica" : parts.join(", ")
    end
  end
  FIELD_LABELS = { publish_at: "giorno e ora", platforms: "social", format: "formato", rubric: "rubrica", idea: "idea" }.freeze

  def initialize(plan, data, today: Date.current, now: Time.current)
    super(plan, data, today:)
    @now = now
  end

  def self.read(plan, path, today: Date.current)
    new(plan, JSON.parse(File.read(path)), today:)
  rescue JSON::ParserError => e
    new(plan, nil, today:).tap { |revision| revision.errors.replace([ "Il file non è un JSON valido: #{e.message.lines.first.strip}" ]) }
  end

  # Le caselle che non si possono più cambiare né togliere.
  def self.locked?(slot, now = Time.current) = slot.post_id.present? || slot.publish_at <= now

  def check
    @checked = true
    return errors if errors.any?

    errors << "Il piano non è in corso: niente modifiche." unless @plan.active?
    errors << "Il titolo non cambia durante il piano: resta «#{@plan.title}»." if title != @plan.title
    if starts_on != @plan.starts_on || ends_on != @plan.ends_on
      errors << "Le date non cambiano durante il piano: dal #{@plan.starts_on} al #{@plan.ends_on}."
    end
    errors << "Gli obiettivi non cambiano durante il piano: lasciali come sono nel file." if goal_keys(goals) != goal_keys(current_goals)
    errors << "Manca il documento del piano." if document.blank?
    errors << "Il documento è troppo lungo (al massimo #{MAX_DOCUMENT} caratteri)." if document.length > MAX_DOCUMENT
    check_calendar
    errors
  end

  def changes
    @changes ||= begin
      by_id = existing.index_by(&:id)
      listed = slots.filter_map { |slot| slot_id(slot) }
      changed = slots.filter_map do |slot|
        current = by_id[slot_id(slot)] or next
        next if self.class.locked?(current, @now)

        fields = FIELD_LABELS.keys.reject { |key| normalized(slot)[key] == normalized(current)[key] }
        [ current, slot, fields ] if fields.any?
      end
      Changes.new(slots.reject { |slot| slot[:id] }, existing.reject { |slot| listed.include?(slot.id) }, changed,
                  document != @plan.document.to_s, deviations != @plan.deviations)
    end
  end

  def apply!
    raise ArgumentError, errors.join(" ") unless valid?

    EditorialPlan.transaction do
      changes.removed.each(&:destroy!)
      changes.changed.each { |slot, values, _| slot.update!(values.slice(:publish_at, :platforms, :format, :rubric, :idea)) }
      changes.added.each { |values| @plan.slots.create!(values.slice(:publish_at, :platforms, :format, :rubric, :idea)) }
      @plan.update!(document:, deviations:, pending_changes: nil, pending_changes_at: nil)
    end
  end

  def summary = changes.summary

  private

  def existing = (@existing ||= @plan.slots.to_a)
  def current_goals = PlanConversation.file_data(@plan)["obiettivi"].map { |goal| goal.transform_keys(&:to_s) }

  def goal_keys(list)
    list.map do |goal|
      goal = goal.transform_keys(&:to_s)
      platform = goal["platform"] || goal["social"]
      [ platform.to_s.downcase.strip, (goal["metric"] || goal["misura"]).to_s.strip, number(goal["target"] || goal["obiettivo"]) ]
    end.sort_by(&:to_s)
  end

  def slot_id(slot) = (Integer(slot[:id].to_s, exception: false) if slot[:id])

  def normalized(slot)
    if slot.is_a?(EditorialPlanSlot)
      { publish_at: slot.publish_at.to_i, platforms: slot.platforms.sort, format: slot.format, rubric: slot.rubric, idea: slot.idea }
    else
      { publish_at: slot[:publish_at]&.to_i, platforms: slot[:platforms].sort, format: slot[:format], rubric: slot[:rubric], idea: slot[:idea] }
    end
  end

  def check_calendar
    list = slots
    by_id = existing.index_by(&:id)
    errors << "Manca il calendario: serve almeno una casella." if list.empty?
    errors << "Troppe caselle (al massimo #{MAX_SLOTS})." if list.size > MAX_SLOTS
    seen = []
    list.each_with_index do |slot, index|
      where = "Casella #{index + 1}"
      if slot[:id]
        id = slot_id(slot)
        current = id && by_id[id]
        unless current
          errors << "#{where}: l'id #{slot[:id]} non è una casella di questo piano (le caselle nuove non hanno id)."
          next
        end
        errors << "#{where}: l'id #{id} compare due volte." if seen.include?(id)
        seen << id
        if self.class.locked?(current, @now)
          errors << "#{where} (id #{id}): #{locked_reason(current)}: non si cambia." if normalized(slot) != normalized(current)
          next
        end
      end
      check_slot(slot, where)
    end
    existing.select { |slot| self.class.locked?(slot, @now) && !seen.include?(slot.id) }.each do |slot|
      errors << "Manca la casella id #{slot.id} (#{slot.describe}): #{locked_reason(slot)}, quindi non si toglie."
    end
  end

  def locked_reason(slot)
    slot.post_id ? "è già collegata al post #{slot.post_id}" : "la sua ora è già passata"
  end
end
