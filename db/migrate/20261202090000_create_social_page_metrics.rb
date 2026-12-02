# Le statistiche di una pagina social giorno per giorno (follower, visualizzazioni, persone raggiunte, interazioni,
# visite), per i grafici della scheda dell'organizzazione. page_metrics_read_at: l'ultima lettura dal social.
class CreateSocialPageMetrics < ActiveRecord::Migration[8.1]
  def change
    create_table :social_page_metrics do |t|
      t.references :social_page, null: false, foreign_key: true
      t.date :measured_on, null: false
      t.integer :followers
      t.integer :views
      t.integer :reach
      t.integer :reach_week
      t.integer :engagements
      t.integer :page_visits
      t.timestamps
    end
    add_index :social_page_metrics, %i[social_page_id measured_on], unique: true

    add_column :social_pages, :page_metrics_read_at, :datetime
  end
end
