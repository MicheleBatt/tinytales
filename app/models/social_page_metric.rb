# Le statistiche di una pagina social in un giorno (il giorno del social), lette dalle sue statistiche (insights):
#
# - followers: i follower della pagina a fine giornata (il totale);
# - views: le visualizzazioni dei contenuti della pagina in quel giorno (la stessa persona conta ogni volta);
# - reach: le persone diverse che li hanno visti in quel giorno;
# - reach_week: le persone diverse che li hanno visti nei 7 giorni fino a quel giorno compreso. Non è la somma
#   dei reach dei 7 giorni: chi torna più giorni conta una volta sola (per Creola il 2/12/2026: 271 contro 290);
# - engagements: le interazioni con i post in quel giorno (reazioni, commenti, condivisioni, clic);
# - page_visits: le visite alla pagina stessa in quel giorno.
# Un valore che il social non ha dato resta nil.
class SocialPageMetric < ApplicationRecord
  FIELDS = %i[followers views reach reach_week engagements page_visits].freeze

  belongs_to :social_page

  validates :measured_on, presence: true
end
