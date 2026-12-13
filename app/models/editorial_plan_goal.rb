# Un obiettivo di un piano editoriale: una misura su un social, con il punto di partenza (salvato all'avvio),
# il valore da raggiungere e il risultato (salvato alla chiusura). Come si misura: PlanMeasure.
class EditorialPlanGoal < ApplicationRecord
  # Le misure, nell'ordine delle pagine: [nome, come si legge].
  METRICS = {
    "followers" => [ "Follower", "all'ultimo giorno letto" ],
    "page_visits" => [ "Visite alla pagina", "media al giorno" ],
    "page_views" => [ "Visualizzazioni della pagina", "media al giorno" ],
    "page_reach" => [ "Persone raggiunte dalla pagina", "media al giorno" ],
    "page_engagements" => [ "Interazioni con la pagina", "media al giorno" ],
    "content_views" => [ "Visualizzazioni", "media per contenuto pubblicato" ],
    "content_reach" => [ "Persone raggiunte", "media per contenuto pubblicato" ],
    "content_reactions" => [ "Reazioni", "media per contenuto pubblicato" ],
    "content_shares" => [ "Condivisioni", "media per contenuto pubblicato" ]
  }.freeze

  belongs_to :editorial_plan
  belongs_to :social_page

  validates :metric, inclusion: { in: METRICS.keys }, uniqueness: { scope: %i[editorial_plan_id social_page_id] }
  validates :target, numericality: { greater_than_or_equal_to: 0 }
  validate :page_of_the_organization

  def label = METRICS.fetch(metric).first
  def reading = METRICS.fetch(metric).last

  def measure(period) = PlanMeasure.value(social_page, metric, period)

  # Il valore di oggi: il risultato, se il piano è concluso; altrimenti la misura del periodo trascorso.
  def current(today = Date.current)
    return final if editorial_plan.completed?

    measure(editorial_plan.measured_period(today))
  end

  # Quanta strada è fatta dal punto di partenza verso l'obiettivo, da 0 a 1 (nil se non si può dire).
  def progress(value = current)
    return if value.nil?

    start = baseline || 0
    return (value >= target ? 1.0 : 0.0) if target == start

    ((value - start) / (target - start)).to_f.clamp(0.0, 1.0)
  end

  def reached?(value = current) = !value.nil? && value >= target

  private

  def page_of_the_organization
    return unless social_page && editorial_plan

    errors.add(:social_page, "non è dell'organizzazione del piano") if social_page.organization_id != editorial_plan.organization_id
  end
end
