# Fase 4 dei piani editoriali: il bilancio finale. Alla chiusura del piano Claude scrive il bilancio (com'è andata, che
# cosa ha funzionato e che cosa no, le lezioni per il prossimo piano): si salva sul piano, va nel PDF del bilancio e
# diventa la memoria del piano successivo. Il lavoro di Claude è una revisione con trigger «final».
class AddFinalReportToEditorialPlans < ActiveRecord::Migration[8.1]
  def change
    add_column :editorial_plans, :final_report, :text
    add_column :editorial_plans, :final_report_at, :datetime

    remove_check_constraint :editorial_plan_reviews, "trigger IN ('auto', 'manual')", name: "editorial_plan_reviews_trigger_valid"
    add_check_constraint :editorial_plan_reviews, "trigger IN ('auto', 'manual', 'final')", name: "editorial_plan_reviews_trigger_valid"
  end
end
