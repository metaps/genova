require 'rails_helper'
require 'open3'

module Genova
  module Github
    describe TokenAuth do
      around do |example|
        env = ENV.to_h
        example.run
      ensure
        ENV.replace(env)
      end

      context 'when a token is specified' do
        before { ENV['GENOVA_GITHUB_TOKEN'] = 'token' }

        it 'clones over HTTPS without including the token in the URI' do
          expect(Client.new('repository').build_clone_uri).to eq('https://github.com/metaps/repository.git')
        end

        it 'does not require an SSH key' do
          ENV.delete('SSH_PRIVATE_KEY')

          expect { CodeManager::Git.new('repository', branch: 'main') }.not_to raise_error
        end

        it 'passes the credential to Git' do
          described_class.configure

          header, = Open3.capture2('git', 'config', '--get-urlmatch', 'http.extraheader', 'https://github.com/metaps/repository.git')
          expect(header.strip).to eq("AUTHORIZATION: basic #{Base64.strict_encode64('x-access-token:token')}")

          other, = Open3.capture2('git', 'config', '--get-urlmatch', 'http.extraheader', 'https://example.com/repository.git')
          expect(other).to be_empty
        end

        it 'rewrites SSH URLs of submodules to HTTPS' do
          described_class.configure

          ['git@github.com:metaps/repository.git', 'ssh://git@github.com/metaps/repository.git'].each do |url|
            rewritten, = Open3.capture2('git', 'ls-remote', '--get-url', url)
            expect(rewritten.strip).to eq('https://github.com/metaps/repository.git')
          end
        end
      end

      context 'when a token is not specified' do
        before { ENV.delete('GENOVA_GITHUB_TOKEN') }

        it 'clones over SSH' do
          expect(Client.new('repository').build_clone_uri).to eq('git@github.com:metaps/repository.git')
        end
      end
    end
  end
end
