# «Il mio account»: la scheda dell'utente e la modifica dei suoi dati (nome, cognome, email, password).
# Ognuno vede e modifica solo il proprio account (anche un admin, da qui): quello di un altro risponde
# «pagina non trovata».
class UsersController < ApplicationController
  before_action :set_user

  def show
    @posts = @user.posts.includes(:organization).order(created_at: :desc).limit(5)
    @posts_count = @user.posts.count
  end

  def edit
  end

  def update
    if @user.update_account(user_params)
      # Cambiando password Devise chiuderebbe l'accesso: si resta dentro con quella nuova.
      bypass_sign_in(@user) if @user.password_changed?
      redirect_to @user, notice: @user.password_changed? ? "Account aggiornato, con la nuova password." : "Account aggiornato.",
                         status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  private

  def set_user
    @user = User.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @user == current_user
  end

  def user_params
    params.expect(user: %i[first_name last_name email current_password password password_confirmation])
  end
end
