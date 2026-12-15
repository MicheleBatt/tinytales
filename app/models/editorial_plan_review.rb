# Una revisione di Claude durante un piano editoriale (fase 3): guarda i giorni da covered_from a covered_to, confronta
# i numeri con gli obiettivi e, se serve, propone modifiche al calendario e alla strategia (in attesa sul piano).
# È un messaggio di Claude nella chat del piano (assistant_message). Parte da sola ogni 7 giorni (trigger «auto»,
# dallo scheduler dell'app) o con il pulsante «Chiedi una revisione adesso» («manual»). Alla chiusura del piano c'è il
# bilancio finale («final»), sull'intero periodo: Claude lo scrive in bilancio.md (PlanFinalReport). Vedi PlanReviews.
class EditorialPlanReview < ApplicationRecord
  TRIGGERS = { "auto" => "automatica", "manual" => "chiesta", "final" => "bilancio finale" }.freeze
  STATUSES = { "running" => "In corso", "done" => "Fatta", "failed" => "Non riuscita" }.freeze

  belongs_to :editorial_plan
  belongs_to :user, optional: true
  belongs_to :assistant_message, optional: true

  validates :trigger, inclusion: { in: TRIGGERS.keys }
  validates :status, inclusion: { in: STATUSES.keys }
  validates :covered_from, :covered_to, presence: true

  STATUSES.each_key { |status| define_method(:"#{status}?") { self.status == status } }

  def trigger_label = TRIGGERS.fetch(trigger)
  def final? = trigger == "final"
  def period = covered_from..covered_to

  # Il messaggio dell'app con cui parte la revisione, nella chat del piano.
  def request_text
    days = covered_from == covered_to ? "il #{I18n.l(covered_from, format: '%-d %B')}" :
                                        "dal #{I18n.l(covered_from, format: '%-d %B')} al #{I18n.l(covered_to, format: '%-d %B')}"
    if final?
      return "📊 **Bilancio finale del piano** (dal #{I18n.l(covered_from, format: '%-d %B')} al #{I18n.l(covered_to, format: '%-d %B %Y')}): " \
             "il piano è concluso. Scrivi il bilancio come dicono le istruzioni in «Alla fine del piano: il bilancio»."
    end

    who = trigger == "auto" ? "automatica, ogni #{EditorialPlan::REVIEW_EVERY} giorni" : "chiesta#{" da #{user.first_name}" if user}"
    "↻ **Revisione del piano** (#{who}): guarda i giorni #{days} e il piano fin qui, come dicono le istruzioni " \
      "in «Durante il piano: le revisioni»."
  end

  def finish!(message, error = nil)
    update!(assistant_message: message, status: (error || message.nil?) ? "failed" : "done", error:)
  end
end
