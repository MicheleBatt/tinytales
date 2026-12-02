# Per i controller che lavorano dentro un'organizzazione (/organizzazioni/:organization_id/…):
# l'organizzazione viene dall'indirizzo, e post e brani si cercano solo fra i suoi.
# Un'organizzazione eliminata, o di cui non si fa parte, non si apre (404), anche se i suoi dati restano.
#
# Vedere è per tutti i membri; creare e modificare i contenuti solo per gli editor (e gli admin): ogni controller
# dichiara le sue azioni di sola lettura con `read_only_actions`, le altre chiedono :edit_content (vedi Ability).
module OrganizationScoped
  extend ActiveSupport::Concern

  included do
    before_action :set_organization
    before_action :authorize_content
    class_attribute :read_only_actions, default: []
  end

  private

  def set_organization
    @organization = Organization.active.find(params[:organization_id])
    raise ActiveRecord::RecordNotFound unless can?(:show, @organization)
  end

  def authorize_content
    authorize!(:edit_content, @organization) unless read_only_actions.include?(action_name.to_sym)
  end
end
