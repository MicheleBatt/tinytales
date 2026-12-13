require "test_helper"

# I piani editoriali: un piano aperto alla volta, avvio con il punto di partenza, misure, andamento e bilancio.
class EditorialPlanTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.parse("2026-12-11 10:00")
    @creola = organizations(:creola)
    @page = social_pages(:facebook)
  end

  def new_plan(**attributes) = @creola.editorial_plans.create!(title: "Piano di prova", user: users(:michele), **attributes)

  def slot(plan, at = plan.starts_on.in_time_zone.change(hour: 18)) = plan.slots.create!(publish_at: at, format: "foto", platforms: %w[facebook], idea: "Un'idea")

  def reading(day, **values) = @page.page_metrics.create!(measured_on: day, **values)

  def published(title, at, kind: "post")
    post = @creola.posts.create!(title:, body: (kind == "story" ? "" : "x"), kind:, user: users(:michele), publish_at: at)
    post.update_columns(status: "published")
    Publication.create!(post:, social_page: @page, remote_id: "r-#{title.parameterize}", remote_kind: kind == "story" ? "story" : "feed")
  end

  test "un'organizzazione ha al massimo un piano in preparazione o in corso; chiuso quello, se ne prepara un altro" do
    plan = new_plan
    second = @creola.editorial_plans.new(title: "Un altro")
    assert_not second.valid?
    assert_match(/già un piano in preparazione o in corso/, second.errors.full_messages.to_sentence)
    assert_raises(ActiveRecord::RecordNotUnique, "anche il database lo impedisce") { second.save!(validate: false) }

    plan.cancel!
    assert plan.cancelled?
    assert_not_nil plan.closed_at
    assert new_plan(title: "Il successivo").preparing?
    assert @creola.editorial_plans.create(title: "Altra organizzazione").invalid?
    assert organizations(:san_michele).editorial_plans.create!(title: "Altra organizzazione").preparing?
  end

  test "la durata è libera, in giorni di calendario; il confronto è con i giorni subito prima, di pari durata" do
    plan = new_plan(starts_on: Date.new(2026, 12, 14), ends_on: Date.new(2026, 12, 18))
    assert_equal 5, plan.duration_days
    assert_equal Date.new(2026, 12, 9)..Date.new(2026, 12, 13), plan.baseline_period
    plan.starts_on, plan.ends_on = Date.new(2026, 12, 20), Date.new(2026, 12, 19)
    assert_not plan.valid?, "la fine non viene prima dell'inizio"
  end

  test "all'avvio si salva il punto di partenza di ogni obiettivo; senza date o senza obiettivi non parte" do
    plan = new_plan
    assert_raises(ArgumentError) { plan.approve! }
    plan.update!(starts_on: Date.new(2026, 12, 12), ends_on: Date.new(2026, 12, 15))
    assert_raises(ArgumentError) { plan.approve! }

    reading(Date.new(2026, 12, 8), followers: 40, views: 10, page_visits: 2)
    reading(Date.new(2026, 12, 11), followers: 44, views: 30, page_visits: 4)
    followers = plan.goals.create!(social_page: @page, metric: "followers", target: 60, rationale: "Perché sì")
    views = plan.goals.create!(social_page: @page, metric: "page_views", target: 40)
    assert_raises(ArgumentError, "senza calendario non parte") { plan.approve! }
    slot(plan)
    plan.approve!

    assert plan.active?
    assert_not_nil plan.approved_at
    assert_equal 44, followers.reload.baseline, "i follower all'ultimo giorno del periodo di confronto"
    assert_equal 20, views.reload.baseline, "le visualizzazioni: media al giorno sui giorni letti"
  end

  test "le misure dei contenuti: media per contenuto, senza le storie di Facebook per visualizzazioni e persone raggiunte" do
    period = Date.new(2026, 12, 1)..Date.new(2026, 12, 10)
    a = published("Primo", Time.zone.parse("2026-12-02 11:00"))
    b = published("Secondo", Time.zone.parse("2026-12-05 11:00"))
    story = published("Storia", Time.zone.parse("2026-12-06 09:00"), kind: "story")
    published("Fuori periodo", Time.zone.parse("2026-11-20 11:00"))
    a.metrics.create!(measured_at: Time.zone.parse("2026-12-03 10:00"), remote_id: "1", total_views: 10, total_reach: 5, total_reactions: 1, total_shares: 0)
    a.metrics.create!(measured_at: Time.zone.parse("2026-12-09 10:00"), remote_id: "1", total_views: 100, total_reach: 50, total_reactions: 4, total_shares: 2)
    b.metrics.create!(measured_at: Time.zone.parse("2026-12-09 10:00"), remote_id: "1", total_views: 200, total_reach: 70, total_reactions: nil, total_shares: nil)
    story.metrics.create!(measured_at: Time.zone.parse("2026-12-09 10:00"), remote_id: "1", total_views: 0, total_reach: 0, total_reactions: 6, total_shares: 1)

    assert_equal 150, PlanMeasure.value(@page, "content_views", period), "l'ultima lettura di ciascuno, la storia no"
    assert_equal 60, PlanMeasure.value(@page, "content_reach", period)
    assert_equal 5, PlanMeasure.value(@page, "content_reactions", period), "senza il contenuto che non ha la misura, con la storia"
    assert_equal 1.5, PlanMeasure.value(@page, "content_shares", period)
    assert_nil PlanMeasure.value(@page, "content_views", Date.new(2026, 10, 1)..Date.new(2026, 10, 5)), "nessun contenuto: nessuna misura"
  end

  test "una misura che il social non ha mai dato non è misurabile" do
    reading(Date.new(2026, 12, 8), followers: 40, views: 10)
    assert PlanMeasure.available?(@page, "page_views")
    assert_not PlanMeasure.available?(@page, "page_visits")
    assert PlanMeasure.available?(@page, "content_shares")
  end

  test "l'andamento usa i giorni trascorsi; finito il periodo, il giorno dopo il prossimo si chiude con i risultati" do
    plan = new_plan(starts_on: Date.new(2026, 12, 9), ends_on: Date.new(2026, 12, 12))
    goal = plan.goals.create!(social_page: @page, metric: "followers", target: 50)
    slot(plan)
    reading(Date.new(2026, 12, 8), followers: 40)
    plan.approve!(Time.zone.parse("2026-12-08 18:00"))
    reading(Date.new(2026, 12, 10), followers: 45)

    assert_equal Date.new(2026, 12, 9)..Date.new(2026, 12, 11), plan.measured_period
    assert_equal 3, plan.days_elapsed
    assert_equal 1, plan.days_left
    assert_equal 45, goal.current
    assert_in_delta 0.5, goal.progress
    assert_not goal.reached?

    reading(Date.new(2026, 12, 12), followers: 52)
    EditorialPlan.close_finished!(@creola, Date.new(2026, 12, 13))
    assert plan.reload.active?, "il giorno dopo la fine si aspetta ancora i numeri"
    EditorialPlan.close_finished!(@creola, Date.new(2026, 12, 14))
    assert plan.reload.completed?
    assert_equal 52, goal.reload.final
    assert goal.reached?
    assert_equal 1.0, goal.progress
  end

  test "un obiettivo vale solo per le pagine dell'organizzazione del piano, una volta per misura" do
    plan = new_plan
    assert_not plan.goals.new(social_page: social_pages(:san_michele_facebook), metric: "followers", target: 10).valid?
    plan.goals.create!(social_page: @page, metric: "followers", target: 10)
    assert_not plan.goals.new(social_page: @page, metric: "followers", target: 20).valid?
    assert_not plan.goals.new(social_page: @page, metric: "like", target: 20).valid?
  end
end
