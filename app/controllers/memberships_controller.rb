# I membri di un'organizzazione: elencati nella sua scheda; gli editor (e gli admin) ne aggiungono uno indicando
# l'email di un utente già registrato e il ruolo (ospite o editor), ne cambiano il ruolo e lo tolgono,
# da pagine apposite. Un editor non cambia né toglie se stesso.
class MembershipsController < ApplicationController
  include OrganizationScoped

  skip_before_action :authorize_content
  before_action { authorize! :manage_members, @organization }
  before_action :set_membership, only: %i[edit update destroy]

  def new
    @membership = @organization.memberships.new(role: "guest")
  end

  def create
    @email = params.dig(:membership, :email).to_s.strip.downcase
    @membership = @organization.memberships.new(user: User.find_by(email: @email), role: params.dig(:membership, :role))
    authorize! :create, @membership

    if @membership.user.nil?
      @membership.errors.add(:base, @email.empty? ? "Indica l'email dell'utente." :
        "Nessun utente con l'email «#{@email}». Chi amministra l'app può crearlo nell'area «Utenti»; poi lo aggiungi qui.")
      render :new, status: :unprocessable_content
    elsif @membership.save
      redirect_to organization_path(@organization, anchor: "membri"), status: :see_other,
                  notice: "#{@membership.user.full_name} fa ora parte di «#{@organization.name}» come #{@membership.role_label.downcase}."
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
    authorize! :update, @membership
  end

  def update
    authorize! :update, @membership
    if @membership.update(role: params.dig(:membership, :role))
      redirect_to organization_path(@organization, anchor: "membri"), status: :see_other,
                  notice: "#{@membership.user.full_name} ora è #{@membership.role_label.downcase} di «#{@organization.name}»."
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    authorize! :destroy, @membership
    @membership.destroy!
    redirect_to organization_path(@organization, anchor: "membri"), status: :see_other,
                notice: "#{@membership.user.full_name} non fa più parte di «#{@organization.name}»."
  end

  private

  def set_membership
    @membership = @organization.memberships.includes(:user).find(params[:id])
  end
end
