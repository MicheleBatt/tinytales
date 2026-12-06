# Un'analisi del contesto di un'organizzazione («✦ Analizza il contesto con Claude»): Claude studia contesto,
# aspetto e stile e scrive il profilo comunicativo in tmp/analisi/<token>/profilo.md; alla fine l'app lo salva
# nell'organizzazione (communication_profile), dove la persona può rivederlo, e cancella la cartella di lavoro.
class ContextAnalysis
  ROOT = Rails.root.join("tmp/analisi")
  PROFILE_FILE = "profilo.md"
  MIN_SIZE = 300
  MAX_SIZE = 30_000

  attr_reader :token, :organization

  def initialize(organization, token: SecureRandom.uuid)
    raise ArgumentError, "token non valido" unless token.to_s.match?(PostSuggestionBatch::TOKEN_FORMAT)

    @organization = organization
    @token = token.to_s
  end

  # Si analizza solo un'organizzazione che ha un contesto raggiungibile (almeno un sito, una cartella o un file).
  def self.possible?(organization) = organization.context_paths.any? || organization.context_hosts.any?

  # La cartella di lavoro: Claude scrive qui il profilo, le fotografie delle pagine, le anteprime.
  def outbox = ROOT.join(token).tap(&:mkpath)

  # Il motore della chat lo usa per riprendere una conversazione: qui si parte sempre da zero.
  def claude_session_id = nil

  def profile_text
    file = outbox.join(PROFILE_FILE)
    file.file? ? file.read(encoding: "UTF-8").scrub.strip : ""
  end

  # Salva nell'organizzazione il profilo scritto da Claude. Restituisce nil, oppure il motivo per cui non va.
  def save!(now: Time.current)
    text = profile_text
    return "Claude non ha salvato il profilo." if text.empty?
    return "il profilo è troppo breve (#{text.size} caratteri): riprova l'analisi." if text.size < MIN_SIZE

    organization.update_columns(communication_profile: text.first(MAX_SIZE), profile_analyzed_at: now, updated_at: now)
    nil
  end

  def discard!
    FileUtils.rm_rf(ROOT.join(token))
    FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(token)) # le regole di ImageMagick di questa analisi
  end
end
