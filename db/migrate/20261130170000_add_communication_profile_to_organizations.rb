# Il profilo comunicativo di un'organizzazione: lo scrive Claude analizzando il suo contesto (contenuti, aspetto del sito,
# stile, tono), la persona lo rivede, e da lì in poi vale per tutte le chat e le proposte.
class AddCommunicationProfileToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :communication_profile, :text
    add_column :organizations, :profile_analyzed_at, :datetime
  end
end
