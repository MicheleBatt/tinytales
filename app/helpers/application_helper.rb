module ApplicationHelper
  # La checklist dei lavori su sito e pagine social (pagina privata su claude.ai).
  # Si cambia con la variabile d'ambiente CHECKLIST_URL.
  CHECKLIST_URL = ENV.fetch("CHECKLIST_URL", "https://claude.ai/artifact/Tos8L3ykB7QKwQzQs2HGaK")

  def checklist_url = CHECKLIST_URL

  # L'organizzazione in cui ci si trova, per la testata: non una appena compilata nel form e non ancora salvata,
  # né una eliminata (che si sta recuperando dal form «Nuova organizzazione»).
  def current_organization
    @organization if @organization&.persisted? && !@organization.deleted_in_database
  end
end
