# Al posto delle Graph API nei test: registra le chiamate e risponde come Facebook.
class FakeFacebookClient
  Call = Data.define(:method, :path, :params, :files, :video)

  attr_reader :calls, :batches
  # L'uso dei limiti di Meta da far finta che Facebook abbia comunicato (FacebookGraph::Usage o nil).
  attr_accessor :last_usage

  def initialize
    @calls = []
    @counter = 0
    @failures = []
    @batches = []
    @insights = {}
    @reactions = {}
    @gets = {}
  end

  # Le statistiche che Facebook darà per un id: insights("1234_999", views: 10, reach: 4, reactions: { "like" => 3 }),
  # oppure un errore: insights("1234_999", error: FacebookGraph::Error.new(...)).
  # shares sono le condivisioni delle statistiche (voce share di post_activity_by_action_type): con 0 la voce manca,
  # come fa Facebook; con nil manca tutta la metrica. reactions vengono dalla lettura del campo del post: senza, quella
  # lettura dà un corpo vuoto; reactions_error la fa fallire.
  def insights(id, views: nil, reach: nil, reactions: nil, shares: nil, error: nil, reactions_error: nil)
    data = [ { "name" => "post_media_view", "values" => [ { "value" => views } ] },
             { "name" => "post_total_media_view_unique", "values" => [ { "value" => reach } ] } ]
    unless shares.nil?
      activity = { "like" => 3 }.merge(shares.positive? ? { "share" => shares } : {})
      data << { "name" => "post_activity_by_action_type", "values" => [ { "value" => activity } ] }
    end
    @insights[id] = error || { "data" => data }
    @reactions[id] = reactions_error || (reactions && reactions_field(reactions))
  end

  # La risposta di una lettura semplice: respond_to_get("video_1", { "post_id" => "77" }).
  def respond_to_get(path, response)
    @gets[path] = response
  end

  # Una risposta per gli indirizzi della batch che corrispondono: respond_to_batch(/period=week/, { "data" => [...] }).
  # Vince sulle risposte preparate con insights.
  def respond_to_batch(pattern, response)
    @batch_responses = (@batch_responses || []) << [ pattern, response ]
  end

  # Come la batch del client vero: per ogni indirizzo la risposta preparata con insights, o un corpo vuoto.
  def batch(paths)
    @batches << paths
    record(:batch, "", { paths: })
    paths.map do |path|
      prepared = (@batch_responses || []).reverse.find { |pattern, _| path.match?(pattern) }
      next prepared.last if prepared

      id = path[%r{\A[^/?]+}]
      path.include?("/insights") ? @insights.fetch(id, {}) : (@reactions[id] || {})
    end
  end

  # Fa fallire le chiamate che corrispondono: fail_on(:post, %r{/feed\z}, "Errore finto").
  # after: n lascia passare le prime n (per far fallire, per esempio, solo la seconda parte di una storia).
  # times: dopo quanti errori la chiamata torna a riuscire (nil = fallisce sempre).
  def fail_on(method, path_pattern, message = "Errore di prova", code: 1, subcode: nil, after: 0, times: nil)
    @failures << [ method, path_pattern, FacebookGraph::Error.new("Facebook: #{message}", code:, subcode:), after, times ]
  end

  # Senza una risposta preparata: un contenitore Instagram è pronto, una foto non pubblicata ha il suo indirizzo
  # e un post Instagram il suo permalink.
  def get(path, params = {})
    record(:get, path, params)
    @gets.fetch(path) do
      case path
      when /\Actr_/ then { "status_code" => "FINISHED" }
      when /\Aphoto_/ then { "images" => [ { "width" => 720, "source" => "https://scontent.fbcdn.net/#{path}-720.jpg" },
                                          { "width" => 1440, "source" => "https://scontent.fbcdn.net/#{path}.jpg" } ] }
      when /\Aigm_/ then { "permalink" => "https://www.instagram.com/p/#{path}/" }
      else {}
      end
    end
  end

  def post(path, params = {}, files: {}, video: false)
    record(:post, path, params, files.transform_values { |f| f[:filename] }, video)
    case path
    when %r{/photos\z} then { "id" => "photo_#{next_id}" }
    when %r{/feed\z} then { "id" => "1234_#{next_id}" }
    when %r{/videos\z} then { "id" => "video_#{next_id}" }
    when %r{/photo_stories\z} then { "success" => true, "post_id" => "story_#{next_id}" }
    when %r{/media\z}
      id = "ctr_#{next_id}"
      params[:upload_type] == "resumable" ? { "id" => id, "uri" => "https://rupload.facebook.com/ig-api-upload/v26.0/#{id}" } : { "id" => id }
    when %r{/media_publish\z} then { "id" => "igm_#{next_id}" }
    when %r{/video_stories\z}
      if params[:upload_phase] == "start"
        id = "vs_#{next_id}"
        { "video_id" => id, "upload_url" => "https://rupload.facebook.com/video-upload/v26.0/#{id}" }
      else
        { "success" => true, "post_id" => "story_#{next_id}" }
      end
    else { "success" => true }
    end
  end

  # Il caricamento del video di una storia su rupload.facebook.com: si registra l'indirizzo e i byte arrivati.
  def upload_video(url, io, size)
    record(:upload, url, { size:, bytes: io.read.bytesize })
    { "success" => true }
  end

  def delete(path)
    record(:delete, path)
    { "success" => true }
  end

  def paths(method = nil)
    calls.select { |c| method.nil? || c.method == method }.map(&:path)
  end

  private

  # Come risponde Facebook al campo reactions con i totali per tipo (alias totale, like, love…).
  def reactions_field(counts)
    types = %w[like love care haha wow sad angry]
    { "totale" => { "summary" => { "total_count" => counts.values.sum } } }
      .merge(types.to_h { |type| [ type, { "summary" => { "total_count" => counts.fetch(type, 0) } } ] })
  end

  def record(method, path, params = {}, files = {}, video = false)
    @calls << Call.new(method:, path:, params:, files:, video:)
    failure = @failures.find { |m, pattern, _| m == method && path.match?(pattern) }
    return unless failure

    failure[3] -= 1 and return if failure[3].to_i.positive?
    if failure[4]
      failure[4] -= 1
      @failures.delete(failure) if failure[4].zero?
    end
    raise failure[2]
  end

  def next_id = (@counter += 1)
end
