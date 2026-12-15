ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require_relative "support/fake_facebook_client"
require_relative "support/fake_video_depot"
require_relative "support/sample_videos"
require_relative "support/fake_plan_review_runner"

# Gli archivi ZIP esportati nei test hanno una cartella loro (vedi PostsController#export): si svuota alla fine della
# suite, dopo tutti i processi paralleli (cancellarli test per test toglieva i file ad altri test ancora in corso).
Minitest.after_run { FileUtils.rm_rf(Rails.root.join("tmp/archivi-test")) }

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    fixtures :all

    # I lavori di Claude in background girano subito, nella richiesta: i dati di prova restano nella sua transazione.
    ClaudeTask.inline = true

    # Nessun test parla davvero con Facebook: ogni test ha il suo client finto.
    setup do
      @facebook = FakeFacebookClient.new
      SocialPublishers::Facebook.client_builder = ->(_page) { @facebook }
      SocialMetrics::Facebook.client_builder = ->(_page) { @facebook }
      SocialImport::Facebook.client_builder = ->(_page) { @facebook }
      # Instagram passa dalle stesse Graph API: stesso client finto, e nessuna attesa vera fra un controllo e l'altro.
      SocialPublishers::Instagram.client_builder = ->(_page) { @facebook }
      SocialPublishers::Instagram.pause = ->(_seconds) {}
      SocialMetrics::Instagram.client_builder = ->(_page) { @facebook }
      SocialImport::Instagram.client_builder = ->(_page) { @facebook }
    end

    # Esegue il blocco con le regole di ImageMagick di una chat che lavora in outbox, come i comandi
    # di bin/assistant lanciati da Claude (ImageMagick scrive solo nella cartella di lavoro, mai in /tmp).
    def with_chat_imagemagick_rules(outbox)
      conversation = AssistantConversation.create!(organization: organizations(:creola), token: outbox.basename.to_s)
      previous = ENV["MAGICK_CONFIGURE_PATH"]
      ENV["MAGICK_CONFIGURE_PATH"] = AssistantRunner.new(conversation).imagemagick_policy.to_s
      yield
    ensure
      ENV["MAGICK_CONFIGURE_PATH"] = previous
      FileUtils.rm_rf(AssistantRunner::POLICY_ROOT.join(outbox.basename.to_s))
    end
  end
end

# L'app è riservata: nei test d'integrazione si entra già come Michele (i test sull'accesso escono prima).
class ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup { sign_in users(:michele) }
end

# I file caricati durante i test (Active Storage del test, in tmp/storage) non servono dopo: via a fine esecuzione.
Minitest.after_run do
  FileUtils.rm_rf(Dir.glob(Rails.root.join("tmp/storage/*")))
  FileUtils.rm_rf(Dir.glob(Rails.root.join("tmp/claude_tasks-test-*"))) # i registri dei lavori di Claude dei test
  FileUtils.rm_rf(Dir.glob(Rails.root.join("tmp/contesto-test-*"))) # le impronte del contesto dei test
end
