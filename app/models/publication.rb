# Il collegamento fra un post e una pagina social su cui esce,
# con l'id del post sul social e l'esito dell'ultima sincronizzazione.
class Publication < ApplicationRecord
  belongs_to :post
  belongs_to :social_page
  has_many :metrics, class_name: "PublicationMetric", dependent: :delete_all

  validates :social_page_id, uniqueness: { scope: :post_id }
  validate :same_organization

  def on_social? = remote_id.present?

  # Programmata, toccava all'app pubblicarla all'ora stabilita, e non è uscita perché l'app era spenta.
  def missed? = missed_at.present? && !on_social?

  def instagram? = social_page.platform == "instagram"

  def video? = remote_kind == "video"

  # Una storia: remote_media_ids sono le sue parti, una per immagine o video.
  def story? = remote_kind == "story"

  # L'ultima lettura delle statistiche (quella del giorno più recente).
  def latest_metric = metrics.order(measured_on: :desc).first

  # Di una storia i social non danno un indirizzo stabile da aprire: si apre la pagina (social_page.url).
  # Instagram dà l'indirizzo del post (instagram.com/p/…) alla pubblicazione: dall'id non si ricava.
  def remote_url
    return unless on_social? && !story?

    case social_page.platform
    when "facebook" then "https://www.facebook.com/#{remote_id}"
    when "instagram" then remote_permalink
    end
  end

  def record_result!(result, post, now: Time.current)
    update!(remote_id: result.remote_id, remote_kind: result.remote_kind,
            remote_media_ids: result.remote_media_ids,
            remote_post_id: (remote_post_id if result.remote_id == remote_id),
            remote_permalink: result.permalink || (remote_permalink if result.remote_id == remote_id),
            synced_media_order: post.ordered_media.map(&:blob_id),
            synced_at: now, sync_error: nil, missed_at: nil)
  end

  def clear_remote!
    update!(remote_id: nil, remote_kind: nil, remote_media_ids: [], remote_post_id: nil, remote_permalink: nil,
            synced_media_order: [], synced_at: nil, sync_error: nil, missed_at: nil)
  end

  private

  # Un post esce solo sulle pagine della sua organizzazione.
  def same_organization
    return unless post && social_page && post.organization_id != social_page.organization_id

    errors.add(:social_page, "non è una pagina dell'organizzazione del post")
  end
end
