require "test_helper"

# I lavori di Claude in background: un thread vero, staccato dalla richiesta, con il registro degli eventi.
class ClaudeTaskTest < ActiveSupport::TestCase
  class FakeRunner
    attr_reader :stopped

    def stop = @stopped = true
  end

  setup do
    ClaudeTask.inline = false
    @key = "prova-#{SecureRandom.uuid}"
  end

  teardown do
    ClaudeTask.inline = true
    FileUtils.rm_f([ ClaudeTask.root.join("#{@key}.json"), ClaudeTask.root.join("#{@key}.ndjson") ])
  end

  def wait_until(timeout: 5)
    deadline = Time.now + timeout
    sleep 0.02 until yield || Time.now > deadline
    assert yield, "tempo scaduto"
  end

  test "il lavoro prosegue in un thread, si legge a passi, non parte due volte e si ferma" do
    gate = Queue.new
    runner = FakeRunner.new
    task = ClaudeTask.start(@key, kind: "prova", organization_id: 7, label: "Claude prova") do |job|
      job.runner = runner
      job.emit(type: "activity", text: "primo")
      gate.pop
      job.emit(type: "delta", text: "secondo")
      job.emit(type: "done", error: nil)
    end

    assert task
    wait_until { task.events[:next] == 1 }
    assert ClaudeTask.live?(@key)
    assert_equal({ events: [ { "type" => "activity", "text" => "primo" } ], next: 1, finished: false,
                   started_at: task.meta["started_at"] }, task.events)
    assert_nil ClaudeTask.start(@key) { flunk "un secondo lavoro con la stessa chiave non parte" }
    assert_equal [ "Claude prova" ], ClaudeTask.running([ 7 ]).map { |meta| meta["label"] }
    assert_empty ClaudeTask.running([ 8 ]), "solo le organizzazioni indicate"

    assert ClaudeTask.stop(@key)
    assert runner.stopped, "il runner riceve stop"
    assert task.stopped?

    gate << :via
    wait_until { !ClaudeTask.live?(@key) }
    result = ClaudeTask.find(@key).events(1)
    assert_equal [ "delta", "done" ], result[:events].map { |event| event["type"] }
    assert result[:finished]
    assert_equal "finished", task.meta["state"]
    assert_not ClaudeTask.stop(@key), "un lavoro finito non c'è più da fermare"
  end

  test "se il lavoro si rompe o non dice di aver finito, la fine arriva lo stesso, con l'errore" do
    ClaudeTask.start(@key) { raise "guasto" }
    wait_until { !ClaudeTask.live?(@key) }
    assert_equal [ { "type" => "done", "error" => "errore interno dell'app (RuntimeError)" } ], ClaudeTask.find(@key).events[:events]

    key = "prova-#{SecureRandom.uuid}"
    ClaudeTask.start(key) { |job| job.emit(type: "delta", text: "a metà") }
    wait_until { !ClaudeTask.live?(key) }
    assert_equal({ "type" => "done", "error" => "Claude si è fermato prima di finire." }, ClaudeTask.find(key).events[:events].last)
  ensure
    FileUtils.rm_f([ ClaudeTask.root.join("#{key}.json"), ClaudeTask.root.join("#{key}.ndjson") ]) if key
  end

  test "un lavoro rimasto «in corso» dopo un riavvio dell'app si chiude con il suo errore" do
    ClaudeTask.root.mkpath
    ClaudeTask.root.join("#{@key}.json").write({ key: @key, state: "running" }.to_json)
    ClaudeTask.root.join("#{@key}.ndjson").write(%({"type":"delta","text":"ciao"}\n))

    result = ClaudeTask.find(@key).events
    assert result[:finished]
    assert_equal [ "delta", "done" ], result[:events].map { |event| event["type"] }
    assert_equal ClaudeTask::INTERRUPTED, result[:events].last["error"]
    assert_nil ClaudeTask.find("prova-#{SecureRandom.uuid}"), "un lavoro mai esistito non si trova"
    assert_raises(ArgumentError) { ClaudeTask.new("../../config/master") }
  end

  test "l'ultimo lavoro di un tipo per un'organizzazione, fra quelli accettati" do
    older = "cerca-#{SecureRandom.uuid}"
    newer = "cerca-#{SecureRandom.uuid}"
    travel_to(1.hour.ago) { ClaudeTask.start(older, organization_id: 7) { |job| job.emit(type: "done") } }
    wait_until { !ClaudeTask.live?(older) }
    ClaudeTask.start(newer, organization_id: 7) { |job| job.emit(type: "done") }
    wait_until { !ClaudeTask.live?(newer) }

    assert_equal newer, ClaudeTask.latest("cerca", 7)&.key
    assert_equal older, ClaudeTask.latest("cerca", 7) { |task| task.key == older }&.key
    assert_nil ClaudeTask.latest("cerca", 8)
  ensure
    [ older, newer ].compact.each { |key| FileUtils.rm_f([ ClaudeTask.root.join("#{key}.json"), ClaudeTask.root.join("#{key}.ndjson") ]) }
  end
end
