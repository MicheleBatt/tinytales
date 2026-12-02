# L'area «Utenti», solo per gli amministratori: l'elenco di tutti gli utenti, la creazione e la modifica
# dei loro dati (password compresa, senza chiedere quella attuale) e delle loro organizzazioni, con un form annidato:
# una riga per ogni organizzazione, con la casella «membro» e il ruolo.
module Admin
  class UsersController < ApplicationController
    # Per chi non è admin quest'area non esiste (404).
    before_action { raise ActiveRecord::RecordNotFound unless can?(:administer, User) }
    before_action :set_user, only: %i[edit update]

    def index
      @users = User.by_name.includes(memberships: :organization)
      @post_counts = Post.group(:user_id).count
    end

    def new
      @user = User.new
      build_memberships
    end

    def create
      @user = User.new(user_params)
      if @user.save
        redirect_to admin_users_path, notice: "Utente #{@user.full_name} creato.", status: :see_other
      else
        build_memberships
        render :new, status: :unprocessable_content
      end
    end

    def edit
      build_memberships
    end

    def update
      if @user.update(user_params)
        # Cambiando la propria password si resta dentro (Devise altrimenti chiuderebbe l'accesso).
        bypass_sign_in(@user) if @user == current_user && @user.saved_change_to_encrypted_password?
        redirect_to admin_users_path, notice: "Utente #{@user.full_name} aggiornato.", status: :see_other
      else
        build_memberships
        render :edit, status: :unprocessable_content
      end
    end

    private

    def set_user
      @user = User.includes(memberships: :organization).find(params[:id])
    end

    # Una riga per ogni organizzazione non eliminata: quelle di cui l'utente è già membro e le altre, da spuntare.
    def build_memberships
      Organization.active.by_name.each do |organization|
        next if @user.memberships.any? { |m| m.organization_id == organization.id }

        @user.memberships.build(organization:, role: "guest").tap { |m| m.member = false }
      end
    end

    def user_params
      permitted = params.expect(user: [ :first_name, :last_name, :email, :admin, :password, :password_confirmation,
                                        memberships_attributes: [ %i[id organization_id role member] ] ])
      permitted = permitted.except(:password, :password_confirmation) if permitted[:password].blank?

      # Amministratore sì o no; ma nessuno si toglie da solo il ruolo, per non restare senza amministratori.
      admin = permitted.delete(:admin)
      permitted[:role] = (admin == "1" || @user == current_user) ? "admin" : nil unless admin.nil?

      # Casella «membro»: tolta su un'appartenenza esistente la cancella, su una nuova non la crea.
      # Le organizzazioni nuove solo fra quelle non eliminate; quelle esistenti non cambiano organizzazione.
      if (rows = permitted[:memberships_attributes])
        active = Organization.active.ids.map(&:to_s)
        permitted[:memberships_attributes] = rows.to_h.values.filter_map do |row|
          member = row.delete("member") == "1"
          if row["id"].present?
            row.delete("organization_id")
            member ? row : row.merge("_destroy" => "1")
          elsif member && active.include?(row["organization_id"].to_s)
            row
          end
        end
      end
      permitted
    end
  end
end
