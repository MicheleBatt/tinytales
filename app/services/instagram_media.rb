# Foto e video pubblicati sull'account Instagram di un'organizzazione, per Claude (bin/assistant instagram): come
# FacebookMedia (elenco, anteprime, scaricamento, con gli stessi controlli), ma dall'account Instagram.
#
# L'account è quello collegato come pagina social dell'organizzazione, se c'è; altrimenti quello che Meta lega alla sua
# pagina Facebook (instagram_business_account), letto con il collegamento della pagina Facebook: così Claude può usare
# come contesto l'Instagram dell'organizzazione anche quando l'app non ci pubblica (decisione di Michele, 16/12/2026).
# Gli album si aprono: ogni foto o video dell'album è una voce a sé, con il testo del post. Le storie no: Instagram
# le dà solo finché sono visibili.
class InstagramMedia < FacebookMedia
  FIELDS = "id,media_type,timestamp,caption,media_url,thumbnail_url,children{id,media_type,media_url,thumbnail_url}".freeze

  def self.for(organization, client: nil)
    instagram = organization.social_page(:instagram)
    return new(instagram, instagram.external_id, "«#{instagram.name}»", client:) if instagram&.connected?

    facebook = organization.social_page(:facebook)
    raise Error, "L'organizzazione non ha né un account Instagram né una pagina Facebook collegati all'app." unless facebook&.connected?

    client ||= FacebookGraph::Client.new(facebook.access_token)
    account = client.get(facebook.external_id, { fields: "instagram_business_account{id,username}" })["instagram_business_account"]
    raise Error, "Alla pagina Facebook «#{facebook.name}» non è collegato nessun account Instagram (professionale)." unless account

    new(facebook, account.fetch("id"), "@#{account['username']}", client:)
  rescue FacebookGraph::Error => e
    raise Error, e.message
  end

  # page: la pagina social il cui collegamento si usa per leggere; account_id: l'id dell'account Instagram.
  def initialize(page, account_id, account_name, client: nil)
    super(page, client:)
    @account_id = account_id
    @account_name = account_name
  end

  def source_name = "instagram"
  def source_label = "dell'account Instagram #{@account_name}"

  def items
    @items ||= paged("#{@account_id}/media", fields: FIELDS).flat_map { |media| entries(media) }.first(MAX_ITEMS)
  end

  private

  def entries(media)
    created_at = time(media["timestamp"])
    children = Array(media.dig("children", "data"))
    return [ item(media, created_at, media["caption"]) ].compact if children.empty?

    children.each_with_index.filter_map do |child, i|
      item(child, created_at, "#{media['caption'].to_s.squish.truncate(70)} (album, #{i + 1}/#{children.size})")
    end
  end

  # Senza media_url (succede, per esempio, con i reel con musica protetta) il file non si può scaricare: si salta.
  def item(media, created_at, text)
    return if media["media_url"].blank?

    video = media["media_type"] == "VIDEO"
    Item.new(kind: video ? "video" : "foto", id: media["id"].to_s, created_at:, text:, width: nil, height: nil,
             duration: nil, source: media["media_url"], preview: video ? media["thumbnail_url"] : media["media_url"])
  end
end
