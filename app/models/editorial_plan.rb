# Un piano editoriale: una strategia di comunicazione a tempo, preparata con Claude in una conversazione guidata,
# con obiettivi misurabili per ogni social (EditorialPlanGoal). L'unico scopo di ogni piano è far crescere
# visibilità e seguito dell'organizzazione sui social, senza spendere soldi. Il calendario a caselle
# (EditorialPlanSlot) dice che cosa pubblicare e quando; ogni casella si collega al post che la realizza.
#
# Stati: in preparazione (la conversazione con Claude) → in corso (approvato: si salva il punto di partenza)
# → concluso (finito il periodo: si salvano i risultati). In preparazione o in corso si può annullare.
# Un'organizzazione ha al massimo un piano in preparazione o in corso: mai due insieme.
#
# La durata la decide il piano (la propone Claude, in giorni di calendario): nessuna durata fissa.
# Ogni misura si confronta con il periodo di pari durata che finisce il giorno prima dell'inizio.
#
# Durante il piano Claude fa una revisione ogni REVIEW_EVERY (EditorialPlanReview, PlanReviews) e può proporre modifiche
# al calendario e alla strategia (PlanRevision): restano in attesa (pending_changes) finché la persona non le applica.
# Obiettivi e date non cambiano più.
#
# Alla chiusura Claude scrive il bilancio finale (final_report, PlanFinalReport): va nel PDF del bilancio (PlanReport)
# e nella memoria dei piani successivi.
class EditorialPlan < ApplicationRecord
  STATUSES = { "preparing" => "In preparazione", "active" => "In corso", "completed" => "Concluso", "cancelled" => "Annullato" }.freeze
  OPEN = %w[preparing active].freeze
  # Le tappe della conversazione guidata con Claude: [nome, che cosa si fa].
  STAGES = {
    1 => [ "Diagnosi", "Claude legge i numeri e dice da dove si parte" ],
    2 => [ "Fatti e risorse", "eventi, materiali, tempo e persone" ],
    3 => [ "Durata e obiettivi", "quanti giorni e quali numeri, social per social" ],
    4 => [ "Strategia", "argomenti, formati, ritmo, tono" ],
    5 => [ "Revisione", "le tue osservazioni" ],
    6 => [ "Proposta finale", "il piano da approvare" ]
  }.freeze
  # Chiuso il periodo, si aspetta un giorno prima del bilancio: i social danno i numeri di un giorno il giorno dopo.
  CLOSING_DELAY = 1.day
  # La revisione automatica: ogni 7 giorni dall'inizio; se ne è appena stata fatta una a mano (da meno di
  # REVIEW_SKIP_RECENT), quella automatica si salta.
  REVIEW_EVERY = 7
  REVIEW_SKIP_RECENT = 2.days
  # Il bilancio finale parte da solo per i piani chiusi da meno di così (quelli più vecchi si chiedono con il pulsante).
  FINAL_REPORT_WITHIN = 30.days

  belongs_to :organization
  belongs_to :user, optional: true
  has_one :assistant_conversation, dependent: :destroy
  has_many :goals, -> { order(:social_page_id, :id) }, class_name: "EditorialPlanGoal", inverse_of: :editorial_plan, dependent: :delete_all
  has_many :slots, -> { chronological }, class_name: "EditorialPlanSlot", inverse_of: :editorial_plan, dependent: :delete_all
  has_many :reviews, -> { order(:created_at, :id) }, class_name: "EditorialPlanReview", inverse_of: :editorial_plan, dependent: :delete_all

  normalizes :title, with: ->(title) { title.squish }
  normalizes :document, :deviations, with: ->(text) { text.strip.presence }

  validates :title, presence: true
  validates :status, inclusion: { in: STATUSES.keys }
  validates :stage, inclusion: { in: STAGES.keys }
  validate :dates_in_order
  validate :one_open_per_organization, if: :open?

  scope :still_open, -> { where(status: OPEN) }
  scope :closed, -> { where.not(status: OPEN) }
  scope :newest_first, -> { order(Arel.sql("COALESCE(starts_on, created_at::date) DESC"), id: :desc) }

  STATUSES.each_key { |status| define_method(:"#{status}?") { self.status == status } }

  def open? = OPEN.include?(status)
  def status_label = STATUSES.fetch(status)

  # I giorni di calendario del piano, inizio e fine compresi.
  def duration_days = ((ends_on - starts_on).to_i + 1 if starts_on && ends_on)

  def period = (starts_on..ends_on if starts_on && ends_on)

  # Il periodo di confronto: stessa durata, fino al giorno prima dell'inizio.
  def baseline_period = (starts_on - duration_days..starts_on - 1 if duration_days)

  # Il periodo trascorso finora (in corso), oppure tutto (concluso). nil prima dell'inizio.
  def measured_period(today = Date.current)
    return period if completed?
    return unless active? && today >= starts_on

    starts_on..[ today, ends_on ].min
  end

  def days_elapsed(today = Date.current) = (measured_period(today)&.count || 0)
  def days_left(today = Date.current) = (active? && ends_on ? [ (ends_on - today).to_i, 0 ].max : 0)

  # C'è una proposta completa di Claude, da approvare?
  def proposal? = preparing? && starts_on.present? && ends_on.present? && document.present? && goals.any? && slots.any?

  # «Approva e avvia»: servono le date (non passate) e almeno un obiettivo. Si salva il punto di partenza di ogni obiettivo.
  def approve!(now = Time.current)
    raise ArgumentError, "Il piano non è in preparazione." unless preparing?
    raise ArgumentError, "Mancano le date del piano." unless starts_on && ends_on
    raise ArgumentError, "Il piano non ha obiettivi." if goals.empty?
    raise ArgumentError, "Il piano non ha il calendario." if slots.empty?
    raise ArgumentError, "La data di inizio è già passata: chiedi a Claude di aggiornare le date." if starts_on < now.to_date

    transaction do
      goals.each { |goal| goal.update!(baseline: goal.measure(baseline_period)) }
      update!(status: "active", approved_at: now)
    end
  end

  # Il bilancio: i risultati di tutto il periodo.
  def close!(now = Time.current)
    raise ArgumentError, "Il piano non è in corso." unless active?

    transaction do
      goals.each { |goal| goal.update!(final: goal.measure(period)) }
      update!(status: "completed", closed_at: now)
    end
  end

  def cancel!(now = Time.current)
    raise ArgumentError, "Il piano è già chiuso." unless open?

    update!(status: "cancelled", closed_at: now)
  end

  # --- Revisioni e modifiche durante il piano ---------------------------------------------------------------------

  # Si può chiedere una revisione: il piano è in corso e ne è passato almeno un giorno intero.
  def reviewable?(today = Date.current) = active? && today > starts_on

  # Il giorno della prossima revisione automatica (nil se non ce ne sono più: l'ultima settimana la chiude il bilancio).
  def next_review_on(today = Date.current)
    return unless active?

    week = [ ((today - starts_on).to_i / REVIEW_EVERY), 0 ].max
    [ week, week + 1 ].map { |k| starts_on + (REVIEW_EVERY * k) }.find { |day| day > starts_on && day <= ends_on && !reviewed_since?(day) }
  end

  # È il momento della revisione automatica: è arrivato il suo giorno e non ce n'è già una (anche chiesta a mano poco prima).
  def review_due?(today = Date.current)
    return false unless reviewable?(today)

    day = starts_on + (REVIEW_EVERY * ((today - starts_on).to_i / REVIEW_EVERY))
    day > starts_on && day <= ends_on && !reviewed_since?(day)
  end

  # I giorni che la prossima revisione guarda: dalla fine della revisione precedente (o dall'inizio) a ieri.
  def review_period(today = Date.current)
    last_day = [ [ today - 1, ends_on ].min, starts_on ].max
    first_day = reviews.where.not(status: "failed").maximum(:covered_to)&.+(1) || starts_on
    [ first_day, last_day ].min..last_day
  end

  def pending_changes? = active? && pending_changes.present?

  # Le modifiche in attesa, come PlanRevision (con il diff e il controllo di oggi).
  def pending_revision = (PlanRevision.new(self, pending_changes) if pending_changes?)

  def propose_changes!(data, now = Time.current) = update!(pending_changes: data, pending_changes_at: now)
  def discard_changes! = update!(pending_changes: nil, pending_changes_at: nil)

  # «Applica le modifiche»: si ricontrollano (nel frattempo il calendario può essere cambiato) e si applicano.
  def apply_changes!
    revision = pending_revision or raise ArgumentError, "Non ci sono modifiche da applicare."
    raise ArgumentError, "Le modifiche non si possono più applicare: #{revision.errors.join(' ')} Chiedi a Claude di aggiornarle." unless revision.valid?

    revision.apply!
    revision.changes
  end

  # Il piano è finito e i numeri del suo ultimo giorno sono arrivati: è ora del bilancio.
  def finished?(today = Date.current) = active? && ends_on && today > ends_on + CLOSING_DELAY

  # Chiude i piani in corso già finiti di un'organizzazione (le pagine li chiedono all'apertura), o di tutte (lo scheduler).
  def self.close_finished!(organization = nil, today = Date.current)
    plans = organization ? organization.editorial_plans : all
    plans.where(status: "active").find_each { |plan| plan.close! if plan.finished?(today) }
  end

  # --- Il bilancio finale -------------------------------------------------------------------------------------------

  # I risultati rimisurati: alla chiusura si usano i numeri già letti; prima del bilancio si rileggono dai social
  # (PlanReviews) e i risultati si aggiornano, perché gli ultimi giorni arrivano con qualche ritardo.
  def remeasure!
    raise ArgumentError, "Il piano non è concluso." unless completed?

    goals.each { |goal| goal.update!(final: goal.measure(period)) }
  end

  def final_review = reviews.select(&:final?).last

  # Il bilancio da far scrivere a Claude in automatico: piano concluso da poco, senza bilancio e senza tentativi.
  def final_report_due?(now = Time.current)
    completed? && final_report.blank? && closed_at && closed_at > now - FINAL_REPORT_WITHIN && !reviews.where(trigger: "final").exists?
  end

  def save_final_report!(text, now = Time.current) = update!(final_report: text.strip, final_report_at: now)

  private

  def reviewed_since?(day) = reviews.where(created_at: (day - REVIEW_SKIP_RECENT).beginning_of_day..).where.not(status: "failed").exists?

  def dates_in_order
    errors.add(:ends_on, "non può essere prima dell'inizio") if starts_on && ends_on && ends_on < starts_on
  end

  def one_open_per_organization
    others = EditorialPlan.still_open.where(organization_id:).where.not(id:)
    errors.add(:base, "C'è già un piano in preparazione o in corso: concludilo o annullalo prima di prepararne un altro.") if others.exists?
  end
end
