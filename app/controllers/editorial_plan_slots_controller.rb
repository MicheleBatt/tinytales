# Le caselle del calendario di un piano in corso: collegare a una casella un post che c'è già, o scollegarlo.
# (Un post nuovo nasce collegato da «Prepara» nella casella: vedi PostsController#new e #create.) Solo editor e admin.
class EditorialPlanSlotsController < ApplicationController
  include OrganizationScoped

  before_action :set_slot

  def link
    post = EditorialPlanSlot.candidate_posts(@slot.editorial_plan, @slot.kind, except: @slot).find_by(id: params[:post_id])
    if post
      @slot.update!(post:)
      redirect_back_to_plan notice: "Casella del #{l(@slot.publish_at, format: '%-d %B')} collegata a «#{post.title}»."
    else
      redirect_back_to_plan alert: "Scegli un post da collegare."
    end
  end

  def unlink
    @slot.update!(post: nil)
    redirect_back_to_plan notice: "Casella del #{l(@slot.publish_at, format: '%-d %B')} scollegata: il post resta."
  end

  private

  def set_slot
    plan = @organization.editorial_plans.find(params[:editorial_plan_id])
    raise ActiveRecord::RecordNotFound unless plan.active?

    @slot = plan.slots.find(params[:id])
  end

  def redirect_back_to_plan(**flash)
    redirect_to organization_editorial_plan_path(@organization, @slot.editorial_plan, anchor: "casella-#{@slot.id}"),
                status: :see_other, **flash
  end
end
