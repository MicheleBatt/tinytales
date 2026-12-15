# Avvia le revisioni di Claude dei piani editoriali in corso (fase 3):
# - start!: una revisione adesso, nella chat del piano (il pulsante «Chiedi una revisione adesso», o lo scheduler);
# - start_due!: quelle automatiche, ogni EditorialPlan::REVIEW_EVERY giorni dall'inizio, e il bilancio finale dei piani
#   appena chiusi (fase 4: start! con trigger «final»). La chiama lo scheduler dell'app ogni minuto: se il computer era
#   spento il giorno giusto, parte alla prima accensione utile. Prima chiude i piani finiti.
# Prima di Claude si rileggono dai social le statistiche delle pagine e dei contenuti, così la revisione parte dai
# numeri di oggi. La revisione è un messaggio dell'app nella chat del piano, seguito dalla risposta di Claude.
module PlanReviews
  # Nei test si sostituisce con un finto, per non lanciare Claude Code.
  mattr_accessor :runner_class, default: PlanRunner
  # Rilegge le statistiche prima di Claude; nei test si sostituisce per non chiamare i social.
  mattr_accessor :stats_refresher, default: ->(plan) { PlanReviews.refresh_stats(plan) }

  module_function

  # Restituisce la revisione, o nil se non si può (piano non in corso o non ancora iniziato, Claude già al lavoro
  # nella chat del piano). Il bilancio («final») si fa sui piani conclusi, sull'intero periodo, e prima rimisura
  # i risultati con i numeri appena riletti.
  def start!(plan, trigger:, user: nil, today: Date.current)
    final = trigger == "final"
    return unless final ? plan.completed? : plan.reviewable?(today)

    conversation = plan.assistant_conversation ||
                   plan.organization.assistant_conversations.create!(token: SecureRandom.uuid, editorial_plan: plan)
    return if ClaudeTask.live?(AssistantReply.task_key(conversation.token))

    period = final ? plan.period : plan.review_period(today)
    review = plan.reviews.create!(trigger:, user:, covered_from: period.begin, covered_to: period.end)
    known = conversation.prepare_outbox!
    message = review.request_text
    conversation.messages.create!(role: "user", content: message)
    url = Rails.application.routes.url_helpers.organization_editorial_plan_path(plan.organization, plan)
    task = AssistantReply.start(conversation, runner_class.new(conversation), message:, known:, url:,
                                label: "Claude sta #{final ? 'scrivendo il bilancio' : 'facendo la revisione'} del piano «#{plan.title}»",
                                before: lambda {
                                  stats_refresher.call(plan)
                                  plan.remeasure! if final
                                },
                                after: ->(reply, error) { review.finish!(reply, error) })
    review.finish!(nil, "Claude stava già lavorando nella chat del piano.") unless task
    review
  end

  def start_due!(today = Date.current, now = Time.current)
    EditorialPlan.close_finished!(nil, today)
    EditorialPlan.where(status: %w[active completed]).includes(:organization).find_each do |plan|
      if plan.active? && plan.review_due?(today)
        Rails.logger.info("[revisioni] parte la revisione automatica di «#{plan.title}» (#{plan.id})")
        start!(plan, trigger: "auto", today:)
      elsif plan.final_report_due?(now)
        Rails.logger.info("[revisioni] parte il bilancio finale di «#{plan.title}» (#{plan.id})")
        start!(plan, trigger: "final", today:)
      end
    rescue StandardError => error
      Rails.logger.error("[revisioni] «#{plan.title}» (#{plan.id}): #{error.class}: #{error.message}")
    end
  end

  # I numeri di oggi: pagine e contenuti pubblicati dall'inizio del piano (non sollevano mai errori).
  def refresh_stats(plan)
    plan.organization.social_pages.each { |page| PageMetrics.refresh(page) }
    published = PostMetrics.readable.where(posts: { organization_id: plan.organization_id, publish_at: plan.starts_on.beginning_of_day.. })
    PostMetrics.refresh(published.includes(:social_page, :post).to_a)
  end
end
