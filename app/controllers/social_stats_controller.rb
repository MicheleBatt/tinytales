# Le statistiche delle pagine social nella scheda dell'organizzazione. Le vedono tutti i membri, anche gli ospiti.
#
# - show: la scheda le mostra subito con le letture salvate, poi il browser chiede questa pagina, che le aggiorna
#   dai social (PageMetrics) e rimanda la sezione (Turbo Stream).
# - page: una sola pagina social con i filtri per periodo (q[periodo], q[dal], q[al]), dentro il suo turbo-frame.
# - report: il PDF di una pagina social con gli stessi filtri.
class SocialStatsController < ApplicationController
  include OrganizationScoped
  self.read_only_actions = %i[show page report]

  before_action :set_page, only: %i[page report]

  def show
    @organization.social_pages.each { |page| PageMetrics.refresh(page) }
    render turbo_stream: turbo_stream.replace("statistiche-social", partial: "organizations/statistiche_social",
                                                                     locals: { organization: @organization })
  end

  def page
    render partial: "organizations/statistiche_pagina", locals: { organization: @organization, page: @page, stats: }
  end

  # Prima aggiorna le letture della pagina, se non sono recenti.
  def report
    PageMetrics.refresh(@page)
    report = PageStatsReport.new(stats, organization: @organization)
    return render(json: { error: "Nessuna statistica di questa pagina nel periodo scelto." }, status: :unprocessable_content) unless report.stats.any?

    send_data report.to_pdf, type: "application/pdf", disposition: "attachment", filename: report.filename
  rescue PageStatsReport::Error => error
    render json: { error: error.message }, status: :internal_server_error
  end

  private

  def set_page
    @page = @organization.social_pages.find(params[:social_page_id])
  end

  def stats
    q = params.fetch(:q, {}).permit(:periodo, :dal, :al)
    PageStats.new(@page, period: q[:periodo], from: PageStats.date(q[:dal]), to: PageStats.date(q[:al]))
  end
end
