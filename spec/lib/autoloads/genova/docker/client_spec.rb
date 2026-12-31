require 'rails_helper'

module Genova
  module Docker
    describe Client do
      describe 'build_image' do
        let(:cipher) { double(Utils::Cipher) }
        let(:code_manager) { double(CodeManager::Git) }
        let(:docker_client) { Genova::Docker::Client.new(code_manager, ::Logger.new($stdout)) }
        let(:executor) { double(Command::Executor) }

        before do
          allow(code_manager).to receive(:base_path).and_return('.')
          allow(Utils::Cipher).to receive(:new).and_return(cipher)

          allow(code_manager).to receive(:repos_path).and_return(Rails.root.to_s)
          allow(File).to receive(:file?).and_return(true)
          allow(File).to receive(:realpath) { |path| File.expand_path(path) }
          allow(Command::Executor).to receive(:call).and_return(0)
          allow(::Docker::Image).to receive(:all).and_return(foo: 'bar')
        end

        context 'when build is string' do
          let(:container_config) do
            {
              name: 'web',
              build: '.'
            }
          end

          it 'should return docker build time' do
            expect(docker_client.build_image(container_config, 'web', 'build-1')).to eq(0.0)
          end

          it 'should return valid command' do
            docker_client.no_cache = true
            docker_client.build_image(container_config, 'web', 'build-1')

            expect(Genova::Command::Executor).to have_received(:call) do |command, _, _|
              expect(command).to match(
                [
                  'docker', 'build', '-t', 'web:latest', '-t', 'web:build-1', '-f', "#{Rails.root}/config/Dockerfile",
                  '--label', /\Acom\.metaps\.genova\.build_key=\w{8}\z/, '--no-cache', "#{Rails.root}/config"
                ]
              )
            end
          end

          it 'passes the requested platform to Docker' do
            docker_client.build_image(container_config, 'web', 'build-1', platform: 'linux/arm64')

            expect(Command::Executor).to have_received(:call).with(
              a_collection_including('--platform', 'linux/arm64'),
              anything,
              filtered_command: a_string_including(' --platform linux/arm64 ')
            )
          end

          it 'passes the build cache to Docker' do
            docker_client.build_image(container_config, 'web', 'build-1', cache: 'example.com/web:buildcache')

            expect(Command::Executor).to have_received(:call) do |command, _, _|
              expect(command.last(5)).to eq(
                [
                  '--cache-from', 'type=registry,ref=example.com/web:buildcache',
                  '--cache-to', 'type=registry,ref=example.com/web:buildcache,mode=max,image-manifest=true,oci-mediatypes=true,ignore-error=true',
                  "#{Rails.root}/config"
                ]
              )
            end
          end
        end

        context 'when the repository contains malicious settings' do
          it 'does not pass the values to a shell' do
            allow(cipher).to receive(:encrypt_format?).and_return(false)
            docker_client.build_image({ name: 'web', build: { target: '$(id)', args: { FOO: "'; id; '" } } }, 'web', 'build-1')

            expect(Command::Executor).to have_received(:call).with(a_collection_including('$(id)', "FOO='; id; '"), anything, anything)
          end

          it 'rejects a context outside the repository' do
            expect { docker_client.build_image({ name: 'web', build: '../..' }, 'web', 'build-1') }
              .to raise_error(Exceptions::ValidationError, /outside the repository/)
          end
        end

        context 'when build is hash' do
          context 'when args is specified' do
            let(:container_config) do
              {
                name: 'web',
                build: {
                  context: '.',
                  args: {
                    FOO: 'foo',
                    BAR: 'bar'
                  }
                }
              }
            end

            it 'should return docker build time' do
              allow(cipher).to receive(:encrypt_format?).and_return(true, false)
              allow(cipher).to receive(:decrypt).and_return('foo', 'bar')

              expect(docker_client.build_image(container_config, 'account_id.dkr.ecr.ap-northeast-1.amazonaws.com/web', 'build-1')).to eq(0.0)
            end
          end

          context 'when secret_args is specified' do
            let(:container_config) do
              {
                name: 'web',
                build: {
                  context: '.',
                  secret_args: {
                    # Secrets Manager
                    FOO: 'arn:aws:secretsmanager:ap-northeast-1:000000000000:secret:baz',

                    # Parameter Store
                    BAR: 'arn:aws:ssm:ap-northeast-1:000000000000:secret:QUZ',
                    BAZ: 'quux'
                  }
                }
              }
            end

            it 'should return valid command' do
              docker_client.build_image(container_config, 'web', 'build-1')

              expect(Genova::Command::Executor).to have_received(:call) do |command, _, _|
                expect(command.last(7)).to eq(
                  ['--build-arg', 'FOO=SecretStringType', '--build-arg', 'BAR=PSParameterValue', '--build-arg', 'BAZ=PSParameterValue', "#{Rails.root}/config"]
                )
              end
            end
          end
        end
      end

      describe 'cache_supported?' do
        let(:docker_client) { Genova::Docker::Client.new(double(CodeManager::Git), ::Logger.new(nil)) }

        it 'returns true if the containerd image store is enabled' do
          allow(::Docker).to receive(:info).and_return('DriverStatus' => [['driver-type', 'io.containerd.snapshotter.v1']])
          expect(docker_client.cache_supported?).to eq(true)
        end

        it 'returns false if the containerd image store is disabled' do
          allow(::Docker).to receive(:info).and_return('DriverStatus' => [['Backing Filesystem', 'extfs']])
          expect(docker_client.cache_supported?).to eq(false)
        end
      end

      describe 'build_image with real files' do
        let(:tmp) { File.realpath(Dir.mktmpdir) }
        let(:repos_path) { "#{tmp}/repository" }
        let(:docker_client) do
          Genova::Docker::Client.new(instance_double(CodeManager::Git, base_path: repos_path, repos_path:), ::Logger.new(nil))
        end

        before do
          FileUtils.mkdir_p(["#{repos_path}/config", "#{repos_path}/app", "#{tmp}/outside"])
          FileUtils.touch(["#{repos_path}/app/Dockerfile", "#{tmp}/outside/Dockerfile"])
          allow(Command::Executor).to receive(:call).and_return(0)
        end

        after { FileUtils.rm_rf(tmp) }

        it 'builds with a symbolic link that stays in the repository' do
          File.symlink("#{repos_path}/app", "#{repos_path}/link")

          expect { docker_client.build_image({ name: 'web', build: '../link' }, 'web', 'build-1') }.not_to raise_error
        end

        it 'rejects a context that is a symbolic link to the outside' do
          File.symlink("#{tmp}/outside", "#{repos_path}/link")

          expect { docker_client.build_image({ name: 'web', build: '../link' }, 'web', 'build-1') }
            .to raise_error(Exceptions::ValidationError, /outside the repository/)
          expect(Command::Executor).not_to have_received(:call)
        end

        it 'rejects a Dockerfile that is outside after Docker cleans the path' do
          FileUtils.mkdir_p(["#{repos_path}/safe/deep", "#{repos_path}/safe/outside"])
          FileUtils.touch("#{repos_path}/safe/outside/Dockerfile")
          File.symlink("#{repos_path}/safe/deep", "#{repos_path}/app/link")
          File.symlink("#{tmp}/outside", "#{repos_path}/app/outside")

          expect { docker_client.build_image({ name: 'web', build: { context: '../app', dockerfile: 'link/../outside/Dockerfile' } }, 'web', 'build-1') }
            .to raise_error(Exceptions::ValidationError, /outside the repository/)
          expect(Command::Executor).not_to have_received(:call)
        end

        it 'rejects a Dockerfile that is a symbolic link to the outside' do
          File.symlink("#{tmp}/outside/Dockerfile", "#{repos_path}/app/Dockerfile.link")

          expect { docker_client.build_image({ name: 'web', build: { context: '../app', dockerfile: 'Dockerfile.link' } }, 'web', 'build-1') }
            .to raise_error(Exceptions::ValidationError, /outside the repository/)
          expect(Command::Executor).not_to have_received(:call)
        end
      end
    end
  end
end
