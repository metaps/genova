module Genova
  module Github
    # Authenticates Git over HTTPS with `GENOVA_GITHUB_TOKEN` instead of an SSH key.
    class TokenAuth
      BASE_URI = 'https://github.com/'.freeze

      class << self
        def enabled?
          ENV['GENOVA_GITHUB_TOKEN'].present?
        end

        # Passed through the environment so that the token is not written to `.git/config`, the
        # command line or the log, and also reaches the Git processes started for submodules.
        def configure
          credential = Base64.strict_encode64("x-access-token:#{ENV.fetch('GENOVA_GITHUB_TOKEN')}")
          configs = [
            ["http.#{BASE_URI}.extraheader", "AUTHORIZATION: basic #{credential}"],
            ["url.#{BASE_URI}.insteadOf", 'git@github.com:'],
            ["url.#{BASE_URI}.insteadOf", 'ssh://git@github.com/']
          ]

          ENV['GIT_CONFIG_COUNT'] = configs.size.to_s
          configs.each_with_index do |(key, value), i|
            ENV["GIT_CONFIG_KEY_#{i}"] = key
            ENV["GIT_CONFIG_VALUE_#{i}"] = value
          end
        end
      end
    end
  end
end
