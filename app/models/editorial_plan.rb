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

  belongs_to :organization
  belongs_to :user, optional: true
  has_one :assistant_conversation, dependent: :destroy
  has_many :goals, -> { order(:social_page_id, :id) }, class_name: "EditorialPlanGoal", inverse_of: :editorial_plan, dependent: :delete_all
  has_many :slots, -> { chronological }, class_name: "EditorialPlanSlot", inverse_of: :editorial_plan, dependent: :delete_all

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

  # Il piano è finito e i numeri del suo ultimo giorno sono arrivati: è ora del bilancio.
  def finished?(today = Date.current) = active? && ends_on && today > ends_on + CLOSING_DELAY

  # Chiude i piani in corso già finiti di un'organizzazione (le pagine li chiedono all'apertura).
  def self.close_finished!(organization, today = Date.current)
    organization.editorial_plans.where(status: "active").find_each { |plan| plan.close! if plan.finished?(today) }
  end

  private

  def dates_in_order
    errors.add(:ends_on, "non può essere prima dell'inizio") if starts_on && ends_on && ends_on < starts_on
  end

  def one_open_per_organization
    others = EditorialPlan.still_open.where(organization_id:).where.not(id:)
    errors.add(:base, "C'è già un piano in preparazione o in corso: concludilo o annullalo prima di prepararne un altro.") if others.exists?
  end
end
