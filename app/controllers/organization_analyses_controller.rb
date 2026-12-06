# «✦ Analizza il contesto con Claude» dalla scheda di un'organizzazione. Claude studia contesto, aspetto e stile
# e scrive il profilo comunicativo; l'app lo salva nell'organizzazione. Claude lavora in background (ClaudeTask):
#   POST /organizzazioni/:id/analisi              avvia l'analisi e risponde subito
#   GET  /organizzazioni/:id/analisi/eventi?da=   gli eventi: { type: "activity" | "status", text: },
#                                                 poi { type: "done", summary:, error:, saved: }
#   POST /organizzazioni/:id/analisi/ferma        ferma Claude
# Se la pagina si chiude l'analisi continua e il profilo si salva lo stesso; riaprendo la scheda si riprende a seguirla.
class OrganizationAnalysesController < ApplicationController
  include OrganizationScoped

  # L'analisi riscrive le impostazioni dell'organizzazione (il profilo comunicativo): editor e admin.
  skip_before_action :authorize_content
  before_action { authorize! :update, @organization }

  # Nei test si sostituisce con un finto, per non lanciare Claude Code.
  cattr_accessor :runner_class, default: ProfileRunner

  def self.task_key(organization) = "analisi-#{organization.id}"

  def create
    unless ContextAnalysis.possible?(@organization)
      return render json: { error: "Per l'analisi serve un contesto: una cartella o un sito, da indicare con «Modifica»." },
                    status: :unprocessable_content
    end

    analysis = ContextAnalysis.new(@organization)
    runner = runner_class.new(analysis)
    task = ClaudeTask.start(self.class.task_key(@organization), kind: "analisi", organization_id: @organization.id,
                            label: "Claude sta analizzando il contesto di #{@organization.name}",
                            url: organization_path(@organization)) do |job|
      work(job, analysis, runner)
    end
    if task
      render json: { started: true, events: organization_analysis_events_path(@organization) }
    else
      analysis.discard!
      render json: { error: "Claude sta già analizzando il contesto di questa organizzazione." }, status: :conflict
    end
  end

  def events
    task = ClaudeTask.find(self.class.task_key(@organization))
    render json: task ? task.events(params[:da]) : { events: [], next: 0, finished: true }
  end

  def stop
    ClaudeTask.stop(self.class.task_key(@organization))
    head :no_content
  end

  private

  # L'analisi, nel thread di ClaudeTask. Il profilo si salva anche se Claude si è fermato dopo averlo scritto
  # (per esempio per il tempo).
  def work(job, analysis, runner)
    job.runner = runner
    extractor = ProposalExtractor.new
    last_line = nil
    runner.run(nil) do |event|
      case event[:type]
      when "delta"
        extractor.push(event[:text])[:lines].each { |line| last_line = line; job.emit(type: "status", text: line.truncate(160)) }
      when "done"
        extractor.finish.each { |line| last_line = line }
        problem = ClaudeTask.app { analysis.save! }
        error = [ event[:error], problem ].compact.join(" · ").presence
        job.emit(type: "done", summary: last_line, error:, saved: problem.nil?)
      else
        job.emit(event)
      end
    end
  ensure
    analysis.discard!
  end
end
