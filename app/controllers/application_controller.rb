class ApplicationController < ActionController::Base
  allow_browser versions: :modern

  # Tutta l'app è riservata: senza accesso si va alla pagina «Entra» (e dopo l'accesso si torna dov'eri).
  before_action :authenticate_user!

  # Permessi (cancancan, vedi Ability): chi non può fare una cosa torna alla pagina iniziale con un avviso;
  # le richieste dal JavaScript (chat, proposte, statistiche) ricevono un errore 403.
  rescue_from CanCan::AccessDenied do
    message = "Non hai i permessi per questa operazione."
    if request.format.html? && !request.xhr?
      redirect_to root_path, alert: message, status: :see_other
    else
      render json: { error: message }, status: :forbidden
    end
  end
end
