namespace :organizations do
  desc "Analizza il contesto di un'organizzazione con Claude e ne salva il profilo comunicativo " \
       "(ORGANIZZAZIONE=<id o nome>, facoltativa se ce n'è una sola): come «✦ Analizza il contesto con Claude» nella scheda"
  task analizza: :environment do
    organization = Organization.lookup!(ENV["ORGANIZZAZIONE"])
    abort "«#{organization.name}» non ha un contesto raggiungibile (siti, cartelle o file): indicalo con «Modifica»." unless ContextAnalysis.possible?(organization)

    analysis = ContextAnalysis.new(organization)
    puts "Analisi del contesto di «#{organization.name}» (#{organization.context_urls.join(', ')})…"
    ProfileRunner.new(analysis).run(nil) do |event|
      case event[:type]
      when "activity" then puts "  · #{event[:text]}"
      when "done"
        problem = analysis.save!
        puts "Claude: #{event[:error]}" if event[:error]
        puts problem ? "Profilo non salvato: #{problem}" : "Profilo comunicativo salvato (#{organization.reload.communication_profile.size} caratteri)."
      end
    end
  rescue ActiveRecord::RecordNotFound => e
    abort "Organizzazione non trovata. #{e.message}"
  ensure
    analysis&.discard!
  end
end
