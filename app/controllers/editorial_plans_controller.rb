# I piani editoriali di un'organizzazione: il piano in corso con il suo andamento, la preparazione di uno nuovo
# (la conversazione guidata con Claude) e l'archivio dei piani conclusi o annullati.
# Vedere è per tutti i membri; preparare e annullare un piano per gli editor (e gli admin).
class EditorialPlansController < ApplicationController
  include OrganizationScoped
  self.read_only_actions = %i[index show]

  before_action :close_finished_plans, only: %i[index show]
  before_action :set_plan, only: %i[show approve cancel]

  def index
    @open_plan = @organization.editorial_plans.still_open.includes(goals: :social_page).first
    @closed_plans = @organization.editorial_plans.closed.newest_first.includes(goals: :social_page)
  end

  # In preparazione la pagina ha la conversazione guidata con Claude; dopo, la conversazione resta da rileggere.
  # Dentro il turbo-frame della proposta (ricaricato dalla chat) basta la parte che cambia.
  def show
    conversation = @plan.assistant_conversation
    @assistant_token = conversation&.token || SecureRandom.uuid
    @assistant_messages = conversation ? conversation.messages.to_a : []
    render partial: "editorial_plans/preparazione", locals: { plan: @plan } if turbo_frame_request? && @plan.preparing?
  end

  # «Approva e avvia»: il piano parte, e si salva il punto di partenza di ogni obiettivo.
  def approve
    @plan.approve!
    redirect_to organization_editorial_plan_path(@organization, @plan),
                notice: "Piano «#{@plan.title}» avviato: dal #{l(@plan.starts_on, format: '%-d %B')} l'app ne misura l'andamento.", status: :see_other
  rescue ArgumentError => e
    redirect_to organization_editorial_plan_path(@organization, @plan), alert: e.message, status: :see_other
  end

  # «Prepara un nuovo piano»: nasce in preparazione; obiettivi, date e strategia arrivano dalla conversazione con Claude.
  def create
    plan = @organization.editorial_plans.new(user: current_user, title: "Piano editoriale di #{l(Date.current, format: '%B %Y')}")
    if plan.save
      redirect_to organization_editorial_plan_path(@organization, plan), status: :see_other
    else
      redirect_to organization_editorial_plans_path(@organization), alert: plan.errors.full_messages.to_sentence, status: :see_other
    end
  rescue ActiveRecord::RecordNotUnique # due clic insieme: l'indice unico ne lascia passare uno solo
    redirect_to organization_editorial_plans_path(@organization), alert: "C'è già un piano in preparazione o in corso.", status: :see_other
  end

  def cancel
    @plan.cancel!
    redirect_to organization_editorial_plans_path(@organization), notice: "Piano «#{@plan.title}» annullato.", status: :see_other
  rescue ArgumentError => e
    redirect_to organization_editorial_plan_path(@organization, @plan), alert: e.message, status: :see_other
  end

  private

  def set_plan
    @plan = @organization.editorial_plans.find(params[:id])
  end

  def close_finished_plans
    EditorialPlan.close_finished!(@organization)
  end
end
