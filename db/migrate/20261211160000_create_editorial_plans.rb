# I piani editoriali: una strategia di comunicazione a tempo, preparata con Claude, con obiettivi misurabili per social.
# Un'organizzazione ha al massimo un piano in preparazione o in corso: mai due insieme (indice unico parziale).
class CreateEditorialPlans < ActiveRecord::Migration[8.1]
  def change
    create_table :editorial_plans do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :title, null: false
      t.string :status, null: false, default: "preparing"
      t.date :starts_on
      t.date :ends_on
      # Il piano scritto da Claude e approvato: diagnosi, strategia, calendario di massima (Markdown).
      t.text :document
      # Le scelte volute dalla persona che si discostano dalla raccomandazione di Claude, con il loro motivo.
      t.text :deviations
      # La tappa della conversazione guidata con Claude (1 diagnosi … 6 proposta finale).
      t.integer :stage, null: false, default: 1
      t.datetime :approved_at
      t.datetime :closed_at
      t.timestamps
    end
    add_check_constraint :editorial_plans, "status IN ('preparing', 'active', 'completed', 'cancelled')", name: "editorial_plans_status_valid"
    add_check_constraint :editorial_plans, "ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on", name: "editorial_plans_dates_in_order"
    add_check_constraint :editorial_plans, "status IN ('preparing', 'cancelled') OR (starts_on IS NOT NULL AND ends_on IS NOT NULL)",
                         name: "editorial_plans_dates_when_started"
    add_check_constraint :editorial_plans, "stage BETWEEN 1 AND 6", name: "editorial_plans_stage_valid"
    add_index :editorial_plans, :organization_id, unique: true, where: "status IN ('preparing', 'active')",
                                                  name: "index_editorial_plans_one_open_per_organization"

    # La conversazione con Claude che prepara il piano: una sola per piano.
    add_reference :assistant_conversations, :editorial_plan, foreign_key: { on_delete: :cascade }, index: { unique: true }

    create_table :editorial_plan_goals do |t|
      t.references :editorial_plan, null: false, foreign_key: { on_delete: :cascade }
      t.references :social_page, null: false, foreign_key: true
      t.string :metric, null: false
      # Il punto di partenza (salvato all'avvio), l'obiettivo e il risultato (salvato alla chiusura).
      t.decimal :baseline, precision: 12, scale: 2
      t.decimal :target, precision: 12, scale: 2, null: false
      t.decimal :final, precision: 12, scale: 2
      # Perché Claude propone proprio quel numero.
      t.text :rationale
      t.timestamps
    end
    add_index :editorial_plan_goals, %i[editorial_plan_id social_page_id metric], unique: true, name: "index_editorial_plan_goals_unique"
    add_check_constraint :editorial_plan_goals,
                         "metric IN ('followers', 'page_visits', 'page_views', 'page_reach', 'page_engagements', " \
                         "'content_views', 'content_reach', 'content_reactions', 'content_shares')",
                         name: "editorial_plan_goals_metric_valid"
  end
end
