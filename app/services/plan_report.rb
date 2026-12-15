# Il PDF del bilancio di un piano editoriale concluso (fase 4, pulsante «Scarica il bilancio in PDF»): i risultati
# obiettivo per obiettivo, l'andamento delle pagine (prima e durante il piano), il bilancio scritto da Claude,
# il calendario con i numeri di ogni contenuto, le revisioni, le scelte divergenti e, in fondo, la strategia.
# La pagina HTML (editorial_plans/bilancio_pdf) la stampa Chrome (ChromePdf), come gli altri report.
class PlanReport
  class Error < StandardError; end

  WORK_ROOT = Rails.root.join("tmp/report")
  # Le misure dei contenuti nel calendario: [campo dell'ultima lettura, nome].
  CONTENT_FIGURES = { total_views: "visualizzazioni", total_reach: "persone", total_reactions: "reazioni", total_shares: "condivisioni" }.freeze
  # I grafici dell'andamento di ogni pagina: [campo, titolo, che cosa si conta].
  PAGE_CHARTS = [ [ :followers, "Follower", "follower" ], [ :views, "Visualizzazioni della pagina", "visualizzazioni" ] ].freeze

  # Nei test si sostituisce, per non lanciare Chrome: printer.(html_path, pdf_path).
  cattr_accessor :printer

  Row = Data.define(:slot, :figures)
  # points: i giorni del piano; before: quelli del periodo di confronto (più il primo del piano, perché le linee si uniscano).
  Chart = Data.define(:page, :title, :label, :points, :before)
  BEFORE_COLOR = "#9AA3B2"

  attr_reader :plan, :generated_at

  # I numeri di ogni contenuto del piano, all'ultima lettura: { post_id => { "facebook" => { visualizzazioni: 120, … } } }.
  def self.content_numbers(plan)
    post_ids = plan.slots.filter_map(&:post_id)
    return {} if post_ids.empty?

    publications = Publication.where(post_id: post_ids).where.not(remote_id: nil).includes(:social_page).to_a
    latest = PublicationMetric.where(publication_id: publications.map(&:id))
                              .select("DISTINCT ON (publication_id) *").order(:publication_id, measured_on: :desc).index_by(&:publication_id)
    publications.each_with_object(Hash.new { |hash, key| hash[key] = {} }) do |publication, numbers|
      metric = latest[publication.id] or next
      numbers[publication.post_id][publication.social_page.platform] = CONTENT_FIGURES.to_h { |field, name| [ name, metric.public_send(field) ] }
    end
  end

  def initialize(plan, now: Time.current)
    @plan = plan
    @generated_at = now
  end

  def organization = plan.organization
  def goals = (@goals ||= plan.goals.includes(:social_page).to_a)
  def measurable_goals = goals.reject { |goal| goal.final.nil? }
  def reached_goals = measurable_goals.select { |goal| goal.reached?(goal.final) }
  def goals_by_page = goals.group_by(&:social_page)

  def rows
    @rows ||= begin
      numbers = self.class.content_numbers(plan)
      plan.slots.includes(:post).map { |slot| Row.new(slot, numbers.fetch(slot.post_id, {})) }
    end
  end

  def slot_counts = rows.map(&:slot).group_by(&:state).transform_values(&:size)

  # I contenuti con più visualizzazioni (sommando i social), i primi n.
  def top_rows(n = 5)
    rows.select { |row| row.figures.any? }.sort_by { |row| -row.figures.values.sum { |f| f["visualizzazioni"].to_i } }.first(n)
  end

  # Dal periodo di confronto alla fine del piano, così si vede la differenza fra prima e durante.
  def chart_period = (plan.baseline_period.first..plan.ends_on)

  def charts
    goals_by_page.keys.flat_map do |page|
      readings = page.page_metrics.where(measured_on: chart_period).order(:measured_on).to_a
      PAGE_CHARTS.filter_map do |field, title, label|
        points = readings.filter_map { |reading| [ reading.measured_on, reading.public_send(field) ] unless reading.public_send(field).nil? }
        during, before = points.partition { |day, _| plan.period.cover?(day) }
        Chart.new(page, title, label, during, before.any? ? before + during.first(1) : []) if during.size > 1
      end
    end
  end

  def reviews = plan.reviews.reject(&:final?).reject(&:running?)

  def html = ApplicationController.render(template: "editorial_plans/bilancio_pdf", layout: false, assigns: { report: self })

  def to_pdf
    WORK_ROOT.mkpath
    dir = Pathname(Dir.mktmpdir("bilancio-", WORK_ROOT))
    html_path = dir.join("bilancio.html")
    pdf_path = dir.join("bilancio.pdf")
    html_path.write(html)
    (printer || ChromePdf.method(:print)).call(html_path.to_s, pdf_path.to_s)
    raise Error, "Chrome non ha prodotto il PDF." unless pdf_path.file? && pdf_path.size.positive?

    pdf_path.binread
  rescue ChromePdf::Error => error
    raise Error, error.message
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  def filename = "bilancio-#{plan.title.parameterize}-#{plan.starts_on.iso8601}-#{plan.ends_on.iso8601}.pdf"

  # Il logo dell'organizzazione dentro la pagina, come negli altri report.
  def logo_data_url = PostsReport.new([], organization:).logo_data_url
end
