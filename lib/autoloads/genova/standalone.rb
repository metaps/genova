module Genova
  # Runs a deployment in a single process, without MongoDB, Redis, Sidekiq and Slack.
  module Standalone
    def self.enabled?
      ENV['GENOVA_STANDALONE'] == 'true'
    end
  end
end
