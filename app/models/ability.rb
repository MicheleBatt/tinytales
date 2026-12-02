# I permessi di TinyTales (cancancan). Chi può fare cosa:
#
# - admin: tutto, su tutte le risorse, anche delle organizzazioni di cui non è membro. Solo lui vede l'elenco di tutte
#   le organizzazioni e l'area «Utenti», e solo lui crea ed elimina organizzazioni e gestisce gli utenti;
# - editor di un'organizzazione: lettura e scrittura su quell'organizzazione. La vede con i suoi membri, ne modifica
#   le impostazioni (dati, contesto, pagine social, analisi del contesto), ne crea, modifica e cancella i contenuti
#   (post, pubblicazione, musicoteca, chat e proposte di Claude), ne aggiunge e toglie i membri e ne cambia i ruoli
#   (ma non cambia né toglie se stesso);
# - guest (ospite) di un'organizzazione: solo lettura. Vede i post, la musicoteca, il report PDF, le informazioni
#   dell'organizzazione e i suoi membri;
# - tutti: il proprio account.
# Chi non è admin non vede niente delle organizzazioni a cui non appartiene, nemmeno che esistono (404).
#
# Sulle organizzazioni:
#   :show            vedere l'organizzazione e tutto quello che contiene (i controller dei contenuti chiedono questo)
#   :index           l'elenco di tutte le organizzazioni (solo admin)
#   :update          modificarne le impostazioni
#   :edit_content    creare e modificare post e brani, usare Claude
#   :manage_members  aggiungere e togliere membri, cambiarne il ruolo
# Sugli utenti, :administer è l'area «Utenti» (tutti gli utenti, i loro dati e le loro organizzazioni): solo admin.
# Anche il link alla checklist dei lavori (:read, :checklist) è solo per gli admin.
class Ability
  include CanCan::Ability

  def initialize(user)
    return unless user

    can %i[read update], User, id: user.id

    if user.admin?
      can :manage, :all
      return
    end

    member_of = user.memberships.pluck(:organization_id)
    editor_of = user.memberships.where(role: "editor").pluck(:organization_id)

    can :show, Organization, id: member_of, deleted: false
    can %i[update edit_content manage_members], Organization, id: editor_of, deleted: false
    can :read, Membership, organization_id: member_of
    can %i[create update destroy], Membership, organization_id: editor_of
    cannot %i[update destroy], Membership, user_id: user.id
  end
end
