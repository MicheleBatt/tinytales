# Il file finora chiamato «logo» è l'icona dell'organizzazione (il simbolo, quello della testata dell'app):
# diventa «icon». Il nome «logo» d'ora in poi indica il logo completo, con l'eventuale nome e payoff.
# In più, il payoff (il motto dell'organizzazione), facoltativo.
class SplitOrganizationIconAndLogo < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE active_storage_attachments SET name = 'icon'
      WHERE record_type = 'Organization' AND name = 'logo'
    SQL
    add_column :organizations, :payoff, :string
  end

  def down
    remove_column :organizations, :payoff
    execute <<~SQL
      DELETE FROM active_storage_attachments
      WHERE record_type = 'Organization' AND name = 'logo'
    SQL
    execute <<~SQL
      UPDATE active_storage_attachments SET name = 'logo'
      WHERE record_type = 'Organization' AND name = 'icon'
    SQL
  end
end
