# Ogni pagina social, post, brano della musicoteca e chat con Claude appartiene a un'organizzazione.
# Quello che c'è già è tutto della Scuola dell'Infanzia di Creola: la creiamo e le assegniamo i dati esistenti.
class AddOrganizationToRecords < ActiveRecord::Migration[8.1]
  TABLES = %i[social_pages posts music_tracks assistant_conversations].freeze

  def up
    TABLES.each { |table| add_reference table, :organization, foreign_key: true }

    if TABLES.any? { |table| select_value("SELECT 1 FROM #{table} LIMIT 1") }
      id = select_value(<<~SQL.squish)
        INSERT INTO organizations (name, email, phone, created_at, updated_at)
        VALUES ('Scuola dell''Infanzia Santa Maria Goretti', 'smgoretti@alice.it', '+39 334 625 0626', NOW(), NOW())
        RETURNING id
      SQL
      TABLES.each { |table| execute("UPDATE #{table} SET organization_id = #{Integer(id)}") }
    end

    TABLES.each { |table| change_column_null table, :organization_id, false }

    # Una sola pagina per social in ogni organizzazione: è la pagina su cui l'organizzazione pubblica.
    add_index :social_pages, %i[organization_id platform], unique: true
  end

  def down
    remove_index :social_pages, %i[organization_id platform]
    TABLES.each { |table| remove_reference table, :organization, foreign_key: true }
    execute("DELETE FROM organizations")
  end
end
