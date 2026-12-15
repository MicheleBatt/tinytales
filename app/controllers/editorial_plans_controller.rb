# I piani editoriali di un'organizzazione: il piano in corso con il suo andamento, la preparazione di uno nuovo
# (la conversazione guidata con Claude) e l'archivio dei piani conclusi o annullati.
# Durante il piano: la revisione di Claude chiesta adesso, e le modifiche che propone, da applicare o scartare.
# Vedere è per tutti i membri; preparare, rivedere, modificare e annullare un piano per gli editor (e gli admin).
class EditorialPlansController < ApplicationController
  include OrganizationScoped
  self.read_only_actions = %i[index show final_report_pdf]

  before_action :close_finished_plans, only: %i[index show]
  before_action :set_plan, only: %i[show approve cancel review apply_changes discard_changes final_report final_report_pdf]

  def index
    @open_plan = @organization.editorial_plans.still_open.includes(goals: :social_page).first
    @closed_plans = @organization.editorial_plans.closed.newest_first.includes(goals: :social_page)
  end

  # In preparazione e in corso la pagina ha la chat con Claude; dopo, la conversazione resta da rileggere.
  # Dentro il turbo-frame (ricaricato dalla chat a ogni risposta) basta la parte che cambia.
  def show
    conversation = @plan.assistant_conversation
    @assistant_token = conversation&.token || SecureRandom.uuid
    @assistant_messages = conversation ? conversation.messages.to_a : []
    return unless turbo_frame_request?

    if @plan.preparing? then render partial: "editorial_plans/preparazione", locals: { plan: @plan }
    elsif @plan.active? then render partial: "editorial_plans/in_corso", locals: { plan: @plan }
    end
  end

  # «Chiedi una revisione adesso»: Claude parte in background, nella chat del piano.
  def review
    review = PlanReviews.start!(@plan, trigger: "manual", user: current_user)
    flash = if review then { notice: "Claude sta facendo la revisione: la trovi nella chat qui a destra." }
    elsif !@plan.reviewable? then { alert: "La revisione si può chiedere dal secondo giorno del piano in corso." }
    else { alert: "Claude sta già lavorando nella chat del piano: aspetta che finisca." }
    end
    redirect_to organization_editorial_plan_path(@organization, @plan), status: :see_other, **flash
  end

  # «Scrivi il bilancio» / «Rifai il bilancio»: a piano concluso, Claude lo scrive in background nella chat del piano.
  def final_report
    review = PlanReviews.start!(@plan, trigger: "final", user: current_user) if @plan.completed?
    flash = if review then { notice: "Claude sta scrivendo il bilancio: ci vuole qualche minuto, poi lo trovi qui." }
    elsif !@plan.completed? then { alert: "Il bilancio si scrive quando il piano è concluso." }
    else { alert: "Claude sta già lavorando a questo piano: aspetta che finisca." }
    end
    redirect_to organization_editorial_plan_path(@organization, @plan, anchor: "bilancio"), status: :see_other, **flash
  end

  # Il PDF del bilancio (anche prima che Claude l'abbia scritto: ci sono comunque i numeri).
  def final_report_pdf
    return redirect_to(organization_editorial_plan_path(@organization, @plan), alert: "Il bilancio c'è solo per i piani conclusi.") unless @plan.completed?

    report = PlanReport.new(@plan)
    send_data report.to_pdf, type: "application/pdf", disposition: "attachment", filename: report.filename
  rescue PlanReport::Error => error
    redirect_to organization_editorial_plan_path(@organization, @plan), alert: "Il PDF non si è potuto preparare: #{error.message}"
  end

  def apply_changes
    changes = @plan.apply_changes!
    redirect_to organization_editorial_plan_path(@organization, @plan), notice: "Modifiche applicate: #{changes.summary}.", status: :see_other
  rescue ArgumentError => e
    redirect_to organization_editorial_plan_path(@organization, @plan), alert: e.message, status: :see_other
  end

  def discard_changes
    @plan.discard_changes! if @plan.pending_changes?
    redirect_to organization_editorial_plan_path(@organization, @plan), notice: "Modifiche di Claude scartate: il piano resta com'è.", status: :see_other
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
