require 'rails_helper'

module Genova
  module Ecr
    describe Client do
      let(:ecr) { double(Aws::ECR::Client) }
      let(:ecr_client) { Ecr::Client.new(::Logger.new($stdout)) }

      before do
        allow(Aws::ECR::Client).to receive(:new).and_return(ecr)
      end

      describe 'authenticate' do
        it 'logs in to the Docker API and the Docker CLI' do
          authorization_token = Base64.strict_encode64('username:password')
          allow(ecr).to receive(:get_authorization_token).and_return(authorization_data: [{ authorization_token: }])

          allow(::Docker).to receive(:authenticate!).and_return(true)
          allow(Command::Executor).to receive(:call).and_return(0)

          ecr_client.authenticate

          expect(::Docker).to have_received(:authenticate!).with(hash_including(username: 'username', password: 'password'))
          expect(Command::Executor).to have_received(:call).with(
            ['docker', 'login', a_string_matching(/\.dkr\.ecr\./), '-u', 'username', '--password-stdin'], anything, filtered_command: a_string_including('-u {FILTERED}'), stdin_data: 'password'
          )
        end

        it 'only logs a warning if the login of the Docker CLI fails' do
          allow(ecr).to receive(:get_authorization_token).and_return(authorization_data: [{ authorization_token: Base64.strict_encode64('username:password') }])
          allow(::Docker).to receive(:authenticate!).and_return(true)
          allow(Command::Executor).to receive(:call).and_return(1)

          output = StringIO.new
          client = Ecr::Client.new(::Logger.new(output))

          expect { client.authenticate }.not_to raise_error
          expect(output.string).to include('`docker login` failed')
        end
      end

      describe 'build_cache' do
        it 'returns the cache tag in the repository of the image' do
          expect(ecr_client.build_cache('app/web')).to match(%r{\A[^/]+\.dkr\.ecr\.[^/]+/app/web:buildcache\z})
        end
      end

      describe 'push_image' do
        let(:image) { double(::Docker::Image) }

        before do
          allow(image).to receive(:tag)
          allow(image).to receive(:push)
          allow(::Docker::Image).to receive(:get).and_return(image)
        end

        context 'when repository exist.' do
          before do
            allow(ecr).to receive(:describe_repositories).and_return(repositories: [{ repository_name: 'repository' }])
          end

          it 'pushes latest and the build tag by default' do
            ecr_client.push_image('build-123', 'repository')

            expect(image).to have_received(:push).with(nil, repo_tag: end_with('/repository:latest')).ordered
            expect(image).to have_received(:push).with(nil, repo_tag: end_with('/repository:build-123')).ordered
            expect(image).to have_received(:push).twice
            expect(::Docker::Image).to have_received(:get).with('repository:build-123')
          end

          it 'tags and pushes only the build tag when push_latest is false' do
            ecr_client.push_image('build-123', 'repository', push_latest: false)

            expect(image).to have_received(:tag).with(repo: end_with('/repository'), tag: 'build-123').once
            expect(image).to have_received(:tag).once
            expect(image).to have_received(:push).with(nil, repo_tag: end_with('/repository:build-123')).once
            expect(image).to have_received(:push).once
          end
        end

        context 'when the push fails.' do
          let(:logger) { instance_double(::Logger, info: nil, warn: nil) }
          let(:ecr_client) { Ecr::Client.new(logger) }

          before do
            allow(ecr).to receive(:describe_repositories).and_return(repositories: [{ repository_name: 'repository' }])
          end

          def reject(tag)
            allow(image).to receive(:push).with(nil, repo_tag: end_with(":#{tag}")) do |&block|
              block.call(%({"status":"Preparing"}\r\n{"errorDetail":{"message":"den))
              block.call(%(ied"},"error":"denied"}\r\n))
            end
          end

          it 'raises an error for the build tag' do
            reject('build-123')

            expect { ecr_client.push_image('build-123', 'repository') }.to raise_error(Exceptions::ImagePushError, /build-123\] denied/)
          end

          it 'raises an error for the latest tag if the task definition uses it' do
            reject('latest')

            expect { ecr_client.push_image('build-123', 'repository', require_latest: true) }.to raise_error(Exceptions::ImagePushError, /latest\] denied/)
          end

          it 'only warns for the latest tag' do
            reject('latest')

            ecr_client.push_image('build-123', 'repository')

            expect(logger).to have_received(:warn).with(/latest\] denied/)
            expect(image).to have_received(:push).with(nil, repo_tag: end_with(':build-123'))
          end
        end

        context 'when repository not exist.' do
          context 'when the create_repository parameter is true' do
            it 'should image push' do
              allow(ecr).to receive(:describe_repositories).and_return(repositories: [])
              allow(ecr).to receive(:create_repository)

              ecr_client.push_image('image_tag', 'repository')
              expect(image).to have_received(:push).twice
            end
          end

          context 'when the create_repository parameter is false' do
            it 'should return error' do
              allow(Settings.ecr).to receive(:create_repository).and_return(false)
              allow(ecr).to receive(:describe_repositories).and_return(repositories: [])
              allow(Aws::ECR::Client).to receive(:new).and_return(ecr)

              expect { ecr_client.push_image('image_tag', 'repository') }.to raise_error(Exceptions::ValidationError)
            end
          end
        end
      end
    end
  end
end
