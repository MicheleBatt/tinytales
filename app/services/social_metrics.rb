# Chi legge davvero le statistiche dei post su una pagina social. Un lettore per piattaforma,
# come per la pubblicazione (SocialPublishers): ognuno traduce i nomi delle sue metriche in views, reach, reazioni e condivisioni.
module SocialMetrics
  # I totali di una pubblicazione dal momento in cui è uscita: visualizzazioni, persone raggiunte, reazioni
  # (il totale, nil se il social non le ha date) con il loro dettaglio per tipo ({ "like" => 19, "love" => 2 })
  # e condivisioni (nil se il social non le ha date).
  Reading = Data.define(:views, :reach, :reactions, :reactions_by_type, :shares) do
    def initialize(views:, reach:, reactions: nil, reactions_by_type: {}, shares: nil)
      super
    end
  end

  # L'esito di una lettura:
  # - readings: { publication_id => Reading } per le pubblicazioni lette;
  # - usage: quanto dei limiti di chiamate è stato usato (FacebookGraph::Usage o nil);
  # - rate_limited: il social ha risposto che le chiamate sono troppe;
  # - errors: i problemi incontrati, da scrivere nel log.
  Result = Data.define(:readings, :usage, :rate_limited, :errors)

  # nil se per quella piattaforma la lettura non c'è ancora.
  def self.for(page)
    case page.platform
    when "facebook" then Facebook.new(page)
    when "instagram" then Instagram.new(page)
    end
  end

  # Le piattaforme di cui l'app sa leggere anche le statistiche della pagina (follower, visualizzazioni…).
  def self.page_stats?(page) = self.for(page).respond_to?(:read_page)
end
