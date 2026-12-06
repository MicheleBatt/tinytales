# Le organizzazioni gestite dall'app: elenco, scheda, creazione, modifica ed eliminazione.
#
# Eliminare non cancella niente: l'organizzazione viene solo segnata come eliminata e sparisce dall'app.
# Creandone una con il nome di un'eliminata, si recupera quella con i dati nuovi.
# Nello stesso form si abilitano e disabilitano le pagine social su cui l'app pubblica.
class OrganizationsController < ApplicationController
  # L'elenco di tutte le organizzazioni, la creazione e l'eliminazione sono solo degli admin: per gli altri queste pagine
  # non esistono (404). Una singola organizzazione la vedono i suoi membri, e la modificano i suoi editor (vedi Ability).
  before_action -> { raise ActiveRecord::RecordNotFound unless can?(:index, Organization) }, only: :index
  before_action -> { raise ActiveRecord::RecordNotFound unless can?(:create, Organization) }, only: %i[new create]
  before_action :set_organization, only: %i[show edit update destroy]
  before_action -> { authorize! action_name == "destroy" ? :destroy : :update, @organization }, only: %i[edit update destroy]

  # La pagina iniziale dopo l'accesso: i post della prima organizzazione dell'utente, se ne ha; altrimenti l'elenco.
  def home
    organization = current_user.first_organization
    redirect_to organization ? organization_posts_path(organization) : organizations_path
  end

  def index
    @organizations = Organization.active.by_name.with_attached_icon.includes(:social_pages)
    @post_counts = Post.where(organization: @organizations).group(:organization_id).count
  end

  def show
    @memberships = @organization.memberships.includes(:user).by_user_name
    @post_counts = @organization.posts.group(:status).count
    @tracks_count = @organization.music_tracks.count
  end

  def new
    @organization = Organization.new
    build_social_pages
  end

  def create
    @organization = Organization.new_or_restored(organization_params)
    restoring = @organization.persisted?

    if @organization.save
      notice = if restoring
        "«#{@organization.name}» era stata eliminata: l'ho recuperata con i dati nuovi, insieme ai suoi post e alla sua musicoteca."
      else
        "Organizzazione «#{@organization.name}» creata."
      end
      redirect_to @organization, notice:, status: :see_other
    else
      render_form :new
    end
  end

  def edit
    build_social_pages
  end

  def update
    if @organization.update(organization_params)
      redirect_to @organization, notice: "Organizzazione «#{@organization.name}» aggiornata.", status: :see_other
    else
      render_form :edit
    end
  end

  # Cancellazione logica: i dati restano nel database.
  def destroy
    @organization.soft_delete!
    redirect_to organizations_path, status: :see_other,
                notice: "Organizzazione «#{@organization.name}» eliminata. I suoi dati restano: " \
                        "per recuperarla, crea una nuova organizzazione con lo stesso nome."
  end

  private

  # Un'organizzazione eliminata, o di cui non si fa parte, non si apre (404).
  def set_organization
    @organization = Organization.active.find(params[:id])
    raise ActiveRecord::RecordNotFound unless can?(:show, @organization)
  end

  # Nel form c'è una sezione per ogni social su cui l'app sa pubblicare, anche se l'organizzazione non ha ancora la pagina.
  def build_social_pages
    SocialPublishers::PLATFORMS.each do |platform|
      @organization.social_pages.build(platform:) unless @organization.social_page(platform)
    end
  end

  # Icona e logo scelti in un form non valido non restano: vanno scelti di nuovo (come per i file dei post e dei brani).
  def render_form(view)
    @images_discarded = Organization::IMAGES.keys.select do |name|
      @organization.attachment_changes.delete(name.to_s).present?.tap { @organization.association(:"#{name}_attachment").reset }
    end
    build_social_pages
    render view, status: :unprocessable_content
  end

  def organization_params
    params.expect(organization: [ :name, :email, :phone, :description, :payoff, :assistant_instructions, :communication_profile, :report_preface,
                                  :icon, :remove_icon, :logo, :remove_logo, context_urls: [],
                                  social_pages_attributes: [ [ :id, :platform, :enabled, :name, :url, :external_id, :access_token ] ] ])
          .tap { |permitted| Organization::IMAGES.each_key { |name| permitted.delete(name) if permitted[name].blank? } }
  end
end
