# Un Claude finto per le revisioni e i bilanci dei piani editoriali (PlanReviews.runner_class): risponde con reply e,
# se file è una lambda, scrive piano.json con quello che restituisce.
class FakePlanReviewRunner
  cattr_accessor :reply, default: "Va tutto bene."
  cattr_accessor :file
  cattr_accessor :messages, default: []

  def initialize(conversation, **)
    @conversation = conversation
  end

  def run(message, attachments: [])
    self.class.messages << message
    @conversation.outbox.join("piano.json").write(file.call(@conversation)) if file
    yield({ type: "delta", text: reply })
    yield({ type: "done", error: nil })
  end

  def stop; end
end
