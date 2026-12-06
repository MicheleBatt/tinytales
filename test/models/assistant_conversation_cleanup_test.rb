require "test_helper"

# All'avvio dell'app si eliminano le chat senza post ferme da più di 30 giorni (aperte su «Nuovo post» e mai salvate).
class AssistantConversationCleanupTest < ActiveSupport::TestCase
  def chat(post: nil, idle: 31.days)
    conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid, post:)
    message = conversation.messages.create!(role: "assistant", content: "Ecco la grafica")
    message.files.attach(io: file_fixture("sample.jpg").open, filename: "grafica.jpg", content_type: "image/jpeg")
    conversation.update_columns(updated_at: idle.ago)
    conversation
  end

  test "elimina con messaggi e file le chat senza post ferme da più di 30 giorni, e solo quelle" do
    old = chat
    recent = chat(idle: 10.days)
    with_post = chat(post: posts(:mensa))
    busy = chat
    CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE[AssistantMessagesController.task_key(busy.token)] = :al_lavoro }

    assert_equal [ old.token ], AssistantConversation.cleanup_orphans!
    assert_not AssistantConversation.exists?(old.id)
    assert_equal 0, AssistantMessage.where(assistant_conversation_id: old.id).count
    assert_equal 0, ActiveStorage::Attachment.where(record_type: "AssistantMessage", record_id: old.messages.ids).count
    assert AssistantConversation.exists?(recent.id), "ferma da poco"
    assert AssistantConversation.exists?(with_post.id), "legata a un post: se ne va solo con il post"
    assert AssistantConversation.exists?(busy.id), "Claude ci sta ancora lavorando"
  ensure
    CLAUDE_TASKS_LOCK.synchronize { CLAUDE_TASKS_LIVE.delete(AssistantMessagesController.task_key(busy.token)) } if busy
  end

  test "il margine si può cambiare (bin/rails assistant:cleanup GIORNI=…)" do
    recent = chat(idle: 10.days)
    assert_empty AssistantConversation.cleanup_orphans!
    assert_equal [ recent.token ], AssistantConversation.cleanup_orphans!(older_than: 7.days)
  end
end
