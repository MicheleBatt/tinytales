# «✦ Analizza il contesto con Claude» dalla scheda di un'organizzazione (POST /organizzazioni/:id/analisi).
# Claude studia contesto, aspetto e stile e scrive il profilo comunicativo; l'app lo salva nell'organizzazione.
# Trasmette, una riga JSON per evento: { type: "activity" | "status", text: }, poi { type: "done", summary:, error: }.
class OrganizationAnalysesController < ApplicationController
  include ActionController::Live
  include OrganizationScoped

  # L'analisi riscrive le impostazioni dell'organizzazione (il profilo comunicativo): editor e admin.
  skip_before_action :authorize_content
  before_action { authorize! :update, @organization }

  # Nei test si sostituisce con un finto, per non lanciare Claude Code.
  cattr_accessor :runner_class, default: ProfileRunner

  def create
    unless ContextAnalysis.possible?(@organization)
      return render json: { error: "Per l'analisi serve un contesto: una cartella o un sito, da indicare con «Modifica»." },
                    status: :unprocessable_content
    end

    stream_analysis(ContextAnalysis.new(@organization))
  end

  private

  def stream_analysis(analysis)
    response.headers["Content-Type"] = "application/x-ndjson"
    response.headers["Cache-Control"] = "no-cache"
    response.headers["Last-Modified"] = Time.now.httpdate # evita che Rack::ETag trattenga lo stream

    extractor = ProposalExtractor.new
    last_line = nil
    runner = runner_class.new(analysis)
    runner.run(nil) do |event|
      case event[:type]
      when "delta"
        extractor.push(event[:text])[:lines].each { |line| last_line = line; send_event(type: "status", text: line.truncate(160)) }
      when "done"
        extractor.finish.each { |line| last_line = line }
        # Il profilo si salva anche se Claude si è fermato dopo averlo scritto (per esempio per il tempo).
        problem = analysis.save!
        error = [ event[:error], problem ].compact.join(" · ").presence
        send_event(type: "done", summary: last_line, error:, saved: problem.nil?)
      else
        send_event(event)
      end
    end
  rescue ActionController::Live::ClientDisconnected, IOError
    runner&.stop
  rescue StandardError => error
    runner&.stop
    Rails.logger.error("Analisi del contesto: #{error.class}: #{error.message}")
    send_event(type: "done", summary: nil, error: "errore interno dell'app (#{error.class})", saved: false)
  ensure
    analysis.discard!
    response.stream.close
  end

  def send_event(event)
    response.stream.write("#{event.to_json}\n")
  end
end
