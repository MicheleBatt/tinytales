# Il deposito temporaneo dei video per Instagram: un bucket di Cloudflare R2 (compatibile S3, giurisdizione UE),
# con le chiavi nelle credenziali cifrate dell'app (sezione r2: access_key_id, secret_access_key, endpoint, bucket).
#
# Perché (prove reali del 12/12/2026): caricato direttamente, Instagram elabora il video mentre lo riceve e, se ci mette
# più di ~30 secondi, lo rifiuta; per questo i video per Instagram avevano un limite di 40 secondi. Da un indirizzo
# esterno invece Instagram lo scarica e lo elabora con calma (60 s e 3 minuti: pronti in 55 e 109 secondi), quindi
# il limite non serve più. Gli indirizzi dei server di Facebook no: Instagram non scarica da lì («Blocked by fwdproxy»).
#
# Il bucket non è pubblico: ogni video ha un link firmato che scade dopo LINK_TTL, e si cancella appena Instagram
# l'ha elaborato. Quelli rimasti per un errore a metà si cancellano alla volta dopo, passato un giorno.
class VideoDepot
  class Error < StandardError; end

  PREFIX = "instagram/"
  LINK_TTL = 3600
  LEFTOVER_AGE = 1.day

  # Nei test: enabled = true con un client finto (client_builder); in test, senza, il deposito non c'è.
  cattr_accessor :enabled, :client_builder

  def self.settings = Rails.application.credentials.r2

  def self.configured?
    return enabled unless enabled.nil?
    return false if Rails.env.test?

    settings.present? && %i[access_key_id secret_access_key endpoint bucket].all? { |key| settings[key].present? }
  end

  def self.client
    return client_builder.call if client_builder

    require "aws-sdk-s3"
    Aws::S3::Client.new(endpoint: settings[:endpoint], region: "auto",
                        access_key_id: settings[:access_key_id], secret_access_key: settings[:secret_access_key])
  end

  def self.bucket = client_builder ? "bucket-di-prova" : settings[:bucket]

  # Carica il file, passa al blocco il link temporaneo e alla fine (anche se il blocco fallisce) lo cancella.
  def self.with_link(path, filename:, content_type:)
    s3 = client
    sweep(s3)
    key = "#{PREFIX}#{SecureRandom.uuid}#{File.extname(filename.to_s).downcase}"
    begin
      File.open(path, "rb") { |io| s3.put_object(bucket:, key:, body: io, content_type:) }
    rescue StandardError => error
      raise Error, "il video non è stato caricato nel deposito temporaneo (#{error.message})"
    end

    begin
      yield link(s3, key)
    ensure
      begin
        s3.delete_object(bucket:, key:)
      rescue StandardError => error
        Rails.logger.warn("[deposito video] #{key} non cancellato (#{error.message}): si cancellerà la prossima volta")
      end
    end
  end

  def self.link(s3, key)
    return s3.presigned_url(key) if s3.respond_to?(:presigned_url) # il client finto dei test

    require "aws-sdk-s3"
    Aws::S3::Presigner.new(client: s3).presigned_url(:get_object, bucket:, key:, expires_in: LINK_TTL)
  end

  # Cancella i video rimasti da pubblicazioni interrotte a metà. Un errore qui non blocca la pubblicazione.
  def self.sweep(s3)
    s3.list_objects_v2(bucket:, prefix: PREFIX).contents.each do |object|
      s3.delete_object(bucket:, key: object.key) if object.last_modified < LEFTOVER_AGE.ago
    end
  rescue StandardError => error
    Rails.logger.warn("[deposito video] pulizia non riuscita (#{error.message})")
  end
end
