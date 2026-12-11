class ApplicationController < ActionController::Base
  allow_browser versions: :modern

  # Tutta l'app è riservata: senza accesso si va alla pagina «Entra» (e dopo l'accesso si torna dov'eri).
  before_action :authenticate_user!

  # Permessi (cancancan, vedi Ability): chi apre una pagina che non può vedere riceve la pagina 403
  # (public/403.html); chi invia un modulo che non può inviare torna alla pagina iniziale con un avviso;
  # le richieste dal JavaScript (chat, proposte, statistiche) ricevono un errore 403 in JSON.
  rescue_from CanCan::AccessDenied do
    message = "Non hai i permessi per questa operazione."
    if request.format.html? && !request.xhr? && request.get?
      render file: Rails.public_path.join("403.html"), status: :forbidden, layout: false, content_type: "text/html"
    elsif request.format.html? && !request.xhr?
      redirect_to root_path, alert: message, status: :see_other
    else
      render json: { error: message }, status: :forbidden
    end
  end
end
