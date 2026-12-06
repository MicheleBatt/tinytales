# All'avvio del server dell'app si eliminano le chat senza post ferme da più di 30 giorni
# (AssistantConversation.cleanup_orphans!): chat aperte su «Nuovo post» e mai salvate, con i loro file.
# Solo per il server (non per console, comandi, test o bin/assistant), in un thread a parte, per non rallentare l'avvio.
Rails.application.config.after_initialize do
  next unless defined?(Rails::Server)

  Thread.new do
    Rails.application.executor.wrap do
      tokens = AssistantConversation.cleanup_orphans!
      Rails.logger.info("[Pulizia chat] eliminate #{tokens.size} chat senza post ferme da più di 30 giorni#{": #{tokens.join(', ')}" if tokens.any?}")
    end
  rescue StandardError => error
    Rails.logger.error("[Pulizia chat] non riuscita: #{error.class}: #{error.message}")
  end
end
