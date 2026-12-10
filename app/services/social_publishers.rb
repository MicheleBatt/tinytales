# Chi pubblica davvero un post su una pagina social. Un publisher per piattaforma.
#
# Ogni publisher sa:
# - publish(post) e, se il social programma da sé, schedule(post);
# - update(publication, post) e remove(publication);
# - check!(post): controlla che il post si possa pubblicare su quel social, senza chiamarlo (formati, durate, limiti):
#   serve quando a pubblicare all'ora stabilita è l'app, per fermare subito un post che allora non uscirebbe;
# - self.native_schedule?(post): se il social programma da sé quel post (Facebook i post, non le storie). Altrimenti
#   all'ora stabilita lo pubblica l'app (SocialScheduler).
module SocialPublishers
  # Un problema da mostrare all'utente così com'è.
  class PublishError < StandardError; end

  # Cosa è stato creato sul social: l'id del post, il tipo, gli id delle foto caricate (o delle parti di una storia),
  # l'indirizzo del post quando il social lo dà (Instagram) e gli avvisi da mostrare.
  Result = Data.define(:remote_id, :remote_kind, :remote_media_ids, :warnings, :permalink) do
    def initialize(remote_id:, remote_kind:, remote_media_ids: [], warnings: [], permalink: nil)
      super
    end
  end

  # I social su cui l'app sa pubblicare: solo queste pagine si possono abilitare.
  PLATFORMS = %w[facebook instagram].freeze

  def self.for(page)
    publisher_class(page).new(page)
  end

  def self.publisher_class(page)
    case page.platform
    when "facebook" then Facebook
    when "instagram" then Instagram
    else raise PublishError, "La pubblicazione su #{page.platform_label} non è ancora disponibile."
    end
  end

  # Se il social di quella pagina programma da sé il post; altrimenti all'ora stabilita lo pubblica l'app.
  def self.native_schedule?(page, post) = publisher_class(page).native_schedule?(post)
end
