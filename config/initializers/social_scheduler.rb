# Il server dell'app pubblica all'ora stabilita i post su Instagram e le storie, che i social non programmano da sé
# (SocialScheduler, app/services/social_scheduler.rb). Solo per il server: non per console, comandi o test.
# Si spegne con SOCIAL_SCHEDULER=0 (per esempio per un secondo server di prova sullo stesso database).
Rails.application.config.after_initialize do
  SocialScheduler.start if SocialScheduler.enabled?
end
