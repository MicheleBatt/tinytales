# All'avvio del server dell'app:
# - si eliminano le chat senza post ferme da più di 7 giorni (AssistantConversation.cleanup_orphans!): chat aperte
#   su «Nuovo post» e mai salvate, con i loro file;
# - poi si cancellano le trascrizioni di Claude Code che l'app non userà più, più vecchie di un giorno: chat cancellate,
#   proposte, analisi e musicoteca (ClaudeTranscriptsCleanup; le sessioni di Claude Code sul computer non si toccano).
# Solo per il server (non per console, comandi, test o bin/assistant), in un thread a parte, per non rallentare l'avvio.
Rails.application.config.after_initialize do
  next unless defined?(Rails::Server)

  Thread.new do
    Rails.application.executor.wrap do
      tokens = AssistantConversation.cleanup_orphans!
      Rails.logger.info("[Pulizia chat] eliminate #{tokens.size} chat senza post ferme da più di 7 giorni#{": #{tokens.join(', ')}" if tokens.any?}")
      removed = ClaudeTranscriptsCleanup.run!
      Rails.logger.info("[Pulizia chat] cancellate #{removed.size} trascrizioni di Claude non più usate#{": #{removed.map { |path| path.basename('.jsonl') }.join(', ')}" if removed.any?}")
    end
  rescue StandardError => error
    Rails.logger.error("[Pulizia chat] non riuscita: #{error.class}: #{error.message}")
  end
end
