# Fase 3 dei piani editoriali: la revisione settimanale di Claude (decisioni di Michele del 15/12/2026).
# - editorial_plan_reviews: ogni revisione (automatica ogni 7 giorni, o chiesta con il pulsante), con i giorni che
#   guarda e il messaggio di Claude nella chat del piano;
# - editorial_plans.pending_changes: le modifiche a calendario e strategia proposte da Claude (il file piano.json),
#   in attesa che la persona le applichi o le scarti. Una sola proposta alla volta: la più recente.
class CreateEditorialPlanReviews < ActiveRecord::Migration[8.1]
  def change
    create_table :editorial_plan_reviews do |t|
      t.references :editorial_plan, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :trigger, null: false
      t.string :status, null: false, default: "running"
      t.date :covered_from, null: false
      t.date :covered_to, null: false
      t.bigint :assistant_message_id
      t.text :error
      t.timestamps
    end
    add_foreign_key :editorial_plan_reviews, :assistant_messages, on_delete: :nullify
    add_check_constraint :editorial_plan_reviews, "trigger IN ('auto', 'manual')", name: "editorial_plan_reviews_trigger_valid"
    add_check_constraint :editorial_plan_reviews, "status IN ('running', 'done', 'failed')", name: "editorial_plan_reviews_status_valid"
    add_check_constraint :editorial_plan_reviews, "covered_to >= covered_from", name: "editorial_plan_reviews_dates_in_order"

    add_column :editorial_plans, :pending_changes, :jsonb
    add_column :editorial_plans, :pending_changes_at, :datetime
  end
end
