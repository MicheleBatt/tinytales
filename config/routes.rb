Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  # L'accesso all'app (Devise): /accesso/entra e /accesso/esci. Niente registrazione né recupero password dal sito.
  devise_for :users, path: "accesso", path_names: { sign_in: "entra", sign_out: "esci" }

  # «Il mio account»: ognuno vede e modifica solo il proprio (/utenti/:id e /utenti/:id/modifica).
  resources :users, path: "utenti", path_names: { edit: "modifica" }, only: %i[show edit update]

  # Solo per gli amministratori: tutti gli utenti, con i loro dati, la password e le organizzazioni.
  namespace :admin, path: "amministrazione" do
    resources :users, path: "utenti", path_names: { new: "nuovo", edit: "modifica" }, except: %i[show destroy]
  end

  # Dopo l'accesso: i post della prima organizzazione dell'utente, o l'elenco delle organizzazioni.
  root "organizations#home"

  # Le organizzazioni, e dentro ciascuna post, musicoteca e Claude: /organizzazioni/1/posts…
  resources :organizations, path: "organizzazioni", path_names: { new: "nuova", edit: "modifica" } do
    resources :posts do
      # «Esporta PDF» dall'elenco: il report dei post filtrati, da scaricare.
      get :report, path: "report", on: :collection
      # «⤓ Esporta ZIP» e «⤒ Importa»: l'archivio completo dei post filtrati, e la sua reimportazione.
      get :export, path: "archivio", on: :collection
      post :import, path: "archivio", on: :collection
      # Visualizzazioni e persone raggiunte aggiornate dai social, chieste dal browser dopo il caricamento (Turbo Stream).
      get :stats, path: "statistiche", on: :collection, as: :statistiche
      # I post pubblicati direttamente sulle pagine social, portati nell'app (SocialImport), chiesti dal browser dopo il caricamento.
      get :import_social, path: "sincronizza", on: :collection, as: :sincronizza
      member do
        patch :publish
        patch :schedule
        patch :unpublish
        # Dal calendario: bozze e programmati trascinati su un altro giorno (l'ora non cambia).
        patch :reschedule, path: "sposta"
        patch :resync
        # «Pubblica ora» sulle pagine dove un programmato non è uscito perché all'ora stabilita l'app era spenta.
        patch :publish_missed, path: "pubblica-mancanti"
        get :preview, path: "anteprima"
        # «Esporta PDF» nella pagina di un post: la sua scheda, come nel report dell'elenco.
        get :pdf
      end
    end

    # La musicoteca: i brani per il sottofondo dei video montati da Claude.
    resources :music_tracks, path: "musicoteca", except: :show do
      # «✦ Compila con Claude»: propone la scheda del brano, senza salvare.
      post :autofill, path: "compila", on: :collection
    end

    # I piani editoriali: il piano in corso con il suo andamento, la preparazione di uno nuovo e l'archivio.
    resources :editorial_plans, path: "piani-editoriali", only: %i[index show create] do
      patch :approve, path: "approva", on: :member
      patch :cancel, path: "annulla", on: :member
      # Durante il piano: la revisione di Claude chiesta adesso, e le modifiche che propone (applicarle o scartarle).
      post :review, path: "revisione", on: :member
      patch :apply_changes, path: "modifiche/applica", on: :member
      delete :discard_changes, path: "modifiche", on: :member
      # A piano concluso: il bilancio di Claude (scriverlo o rifarlo) e il suo PDF.
      post :final_report, path: "bilancio", on: :member
      get :final_report_pdf, path: "bilancio.pdf", on: :member
      # Le caselle del calendario: si collegano al post che le realizza (o si scollegano).
      resources :slots, path: "caselle", controller: "editorial_plan_slots", only: [] do
        patch :link, path: "collega", on: :member
        patch :unlink, path: "scollega", on: :member
      end
    end

    # La chat con l'assistente nelle pagine di creazione e modifica dei post.
    post "assistente/messaggi", to: "assistant_messages#create", as: :assistant_messages
    get "assistente/:token/eventi", to: "assistant_messages#events", as: :assistant_events
    post "assistente/:token/ferma", to: "assistant_messages#stop", as: :stop_assistant
    get "assistente/file/:token/:name", to: "assistant_files#show", as: :assistant_file,
        constraints: { name: /[^\/]+/ }, format: false

    # I membri dell'organizzazione: elencati nella scheda; gli editor (e gli admin) li aggiungono, ne cambiano il ruolo
    # e li tolgono da pagine apposite (/membri/nuovo, /membri/:id/modifica).
    resources :memberships, path: "membri", path_names: { new: "nuovo", edit: "modifica" }, only: %i[new create edit update destroy]

    # Le statistiche delle pagine social nella scheda, aggiornate dai social e chieste dal browser dopo il caricamento.
    get "statistiche-social", to: "social_stats#show", as: :social_stats
    # Le statistiche di una pagina social con i filtri per periodo (dentro la scheda), e il loro PDF.
    get "statistiche-social/:social_page_id", to: "social_stats#page", as: :social_page_stats
    get "statistiche-social/:social_page_id/pdf", to: "social_stats#report", as: :social_page_stats_report

    # «✦ Analizza il contesto con Claude» dalla scheda: il profilo comunicativo dell'organizzazione.
    post "analisi", to: "organization_analyses#create", as: :analysis
    get "analisi/eventi", to: "organization_analyses#events", as: :analysis_events
    post "analisi/ferma", to: "organization_analyses#stop", as: :stop_analysis

    # «Proponi post con Claude» dall'elenco: proposte in background, da approvare o annullare.
    post "proposte", to: "post_suggestions#create", as: :post_suggestions
    get "proposte/:token/eventi", to: "post_suggestions#events", as: :post_suggestion_events
    post "proposte/:token/ferma", to: "post_suggestions#stop", as: :stop_post_suggestions
    post "proposte/:token/approva", to: "post_suggestions#approve", as: :approve_post_suggestions
    post "proposte/:token/:id/approva", to: "post_suggestions#approve_one", as: :approve_post_suggestion,
         constraints: { id: /\d+/ }
    delete "proposte/:token/:id", to: "post_suggestions#discard_one", as: :discard_post_suggestion, constraints: { id: /\d+/ }
    delete "proposte/:token", to: "post_suggestions#destroy", as: :post_suggestion
    get "proposte/:token/file/:name", to: "post_suggestions#file", as: :post_suggestion_file,
        constraints: { name: /[^\/]+/ }, format: false
  end
end
