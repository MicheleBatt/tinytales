# Il PDF delle statistiche di una pagina social (pulsante «⤓ Esporta PDF» nella scheda dell'organizzazione),
# con il periodo scelto nei filtri: i numeri principali, alcuni indicatori, i grafici dell'andamento, i post più visti,
# la tabella dei dati e come leggerli. La pagina HTML (organizations/statistiche_pdf) la stampa Chrome (ChromePdf).
class PageStatsReport
  class Error < StandardError; end

  WORK_ROOT = Rails.root.join("tmp/report")
  TOP_POSTS = 10

  # Nei test si sostituisce, per non lanciare Chrome: printer.(html_path, pdf_path).
  cattr_accessor :printer

  attr_reader :stats, :organization, :generated_at

  def initialize(stats, organization:, now: Time.current)
    @stats = stats
    @organization = organization
    @generated_at = now
  end

  def page = stats.page

  def html = ApplicationController.render(template: "organizations/statistiche_pdf", layout: false, assigns: { report: self })

  def to_pdf
    WORK_ROOT.mkpath
    dir = Pathname(Dir.mktmpdir("statistiche-", WORK_ROOT))
    html_path = dir.join("statistiche.html")
    pdf_path = dir.join("statistiche.pdf")
    html_path.write(html)
    (printer || ChromePdf.method(:print)).call(html_path.to_s, pdf_path.to_s)
    raise Error, "Chrome non ha prodotto il PDF." unless pdf_path.file? && pdf_path.size.positive?

    pdf_path.binread
  rescue ChromePdf::Error => error
    raise Error, error.message
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  def filename
    "statistiche-#{page.platform}-#{organization.name.parameterize}-#{stats.first_day&.iso8601}-#{stats.last_day&.iso8601}.pdf"
  end

  # Il logo dell'organizzazione dentro la pagina, come nel report dei post.
  def logo_data_url = PostsReport.new([], organization:).logo_data_url
end
