# Il calendario a caselle di un piano editoriale: ogni casella è un contenuto previsto (giorno e ora, social, formato,
# rubrica, idea), proposto da Claude con il piano. Mentre il piano è in corso, la casella si collega al post che la
# realizza (uno per casella): così si vede che cosa è pronto, programmato, pubblicato o saltato.
class CreateEditorialPlanSlots < ActiveRecord::Migration[8.1]
  def change
    create_table :editorial_plan_slots do |t|
      t.references :editorial_plan, null: false, foreign_key: { on_delete: :cascade }
      t.references :post, foreign_key: { on_delete: :nullify }, index: { unique: true }
      t.datetime :publish_at, null: false
      t.string :format, null: false
      t.string :platforms, array: true, null: false, default: []
      t.string :rubric
      t.text :idea, null: false
      t.timestamps
    end
    add_index :editorial_plan_slots, %i[editorial_plan_id publish_at]
    add_check_constraint :editorial_plan_slots, "format IN ('foto', 'album', 'video', 'testo', 'storia')",
                         name: "editorial_plan_slots_format_valid"
    add_check_constraint :editorial_plan_slots, "cardinality(platforms) > 0", name: "editorial_plan_slots_with_platforms"
  end
end
