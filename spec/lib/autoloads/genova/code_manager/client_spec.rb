require 'rails_helper'

module Genova
  module CodeManager
    describe Git do
      let(:git) { double(::Git) }

      before do
        allow(File).to receive(:file?).and_return(true)
        allow(FileUtils).to receive(:rm_rf)
        allow(::Git).to receive(:clone)
        allow(::Git).to receive(:open).and_return(git)
      end

      let(:code_manager) { CodeManager::Git.new('repository', branch: 'master') }

      describe 'initialize' do
        context 'when repository name is valid' do
          it 'should not raise error' do
            expect { CodeManager::Git.new('genova-api_v2.0', branch: 'feature/foo') }.not_to raise_error
          end
        end

        context 'when repository name is invalid' do
          ['../../..', '../../../../..', '..', '.', 'foo/bar', 'foo/../..', '', nil].each do |repository|
            it "should raise error for #{repository.inspect}" do
              expect { CodeManager::Git.new(repository, branch: 'master') }.to raise_error(Genova::Exceptions::InvalidArgumentError)
              expect(FileUtils).not_to have_received(:rm_rf)
            end
          end
        end

        context 'when branch name starts with hyphen' do
          it 'should raise error' do
            expect { CodeManager::Git.new('repository', branch: '--orphan=foo') }.to raise_error(Genova::Exceptions::InvalidArgumentError)
          end
        end

        context 'when tag name starts with hyphen' do
          it 'should raise error' do
            expect { CodeManager::Git.new('repository', tag: '-v1.0.0') }.to raise_error(Genova::Exceptions::InvalidArgumentError)
          end
        end
      end

      describe 'pull' do
        it 'should get latest source' do
          allow(code_manager).to receive(:clone)
          allow(git).to receive(:fetch)
          allow(git).to receive(:clean)
          allow(git).to receive(:checkout)
          allow(git).to receive(:branch)
          allow(git).to receive(:reset_hard)
          allow(git).to receive(:submodule_update)
          allow(git).to receive(:log)

          expect { code_manager.update }.to_not raise_error
        end
      end

      describe 'deploy_config' do
        let(:config) { { clusters: [] } }

        it 'should return config' do
          allow(code_manager).to receive(:fetch_config).and_return({ clusters: [] })

          expect(code_manager.deploy_config).to be_a(Genova::Config::DeployConfig)
        end
      end

      describe 'task_definition_config_path' do
        it 'should return task definition path' do
          expect(code_manager.task_definition_config_path('./config/deploy/path.yml')).to eq("#{code_manager.base_path}/config/deploy/path.yml")
        end
      end

      describe 'paths of the repository' do
        let(:tmp) { File.realpath(Dir.mktmpdir) }
        let(:repos_path) { code_manager.repos_path }

        before do
          allow(Rails).to receive(:root).and_return(Pathname(tmp))
          FileUtils.mkdir_p(["#{repos_path}/config", "#{repos_path}/shared", "#{tmp}/outside"])
          File.write("#{repos_path}/shared/web.yml", 'family: web')
          File.write("#{tmp}/outside/web.yml", 'family: outside')
        end

        after { FileUtils.remove_entry(tmp) }

        it 'should allow a parent directory inside the repository' do
          expect(code_manager.task_definition_config_path('config/../shared/web.yml')).to eq("#{repos_path}/shared/web.yml")
        end

        it 'should reject a task definition outside the repository' do
          path = Pathname("#{tmp}/outside/web.yml").relative_path_from(Pathname("#{repos_path}/config"))

          expect { code_manager.task_definition_config_path("config/#{path}") }
            .to raise_error(Exceptions::ValidationError, /outside the repository/)
        end

        it 'should reject a task definition that is a symbolic link to the outside' do
          File.symlink("#{tmp}/outside/web.yml", "#{repos_path}/config/web.yml")

          expect { code_manager.task_definition_config_path('config/web.yml') }
            .to raise_error(Exceptions::ValidationError, /outside the repository/)
        end

        it 'should reject deploy.yml that is a symbolic link to the outside' do
          File.symlink("#{tmp}/outside/web.yml", "#{repos_path}/config/deploy.yml")

          expect { code_manager.deploy_config }.to raise_error(Exceptions::ValidationError, /outside the repository/)
        end
      end

      describe 'origin_branches' do
        it 'should return origin branches' do
          allow(code_manager).to receive(:clone)

          branch_1 = double(::Git::Branch)
          allow(branch_1).to receive(:name).and_return('master')

          branch_2 = double(::Git::Branch)
          allow(branch_2).to receive(:name).and_return('->')

          branches = double(::Git::Branches)
          allow(branches).to receive(:remote).and_return([branch_1, branch_2])

          allow(git).to receive(:fetch)
          allow(git).to receive(:branches).and_return(branches)

          expect(code_manager.origin_branches.size).to eq(1)
        end

        context 'when fetch fails' do
          let(:error) { ::Git::Error.new('fetch failed') }

          before do
            allow(code_manager).to receive(:clone)
            allow(code_manager).to receive(:sleep)
            allow(git).to receive(:branches).and_return(double(::Git::Branches, remote: []))
          end

          it 'should retry a transient failure' do
            calls = 0
            allow(git).to receive(:fetch) do
              calls += 1
              raise error if calls < Genova::CodeManager::Git::FETCH_ATTEMPTS
            end

            expect(code_manager.origin_branches).to eq([])
            expect(git).to have_received(:fetch).exactly(Genova::CodeManager::Git::FETCH_ATTEMPTS).times
          end

          it 'should raise after the final attempt' do
            allow(git).to receive(:fetch).and_raise(error)

            expect { code_manager.origin_branches }.to raise_error(::Git::Error)
            expect(git).to have_received(:fetch).exactly(Genova::CodeManager::Git::FETCH_ATTEMPTS).times
          end
        end
      end

      describe 'find_commit' do
        let(:tag) { double(::Git::Object::Tag) }

        it 'should return commit id' do
          allow(code_manager).to receive(:clone)
          allow(git).to receive(:fetch)
          allow(tag).to receive(:sha).and_return('id')
          allow(git).to receive(:tag).and_return(tag)

          expect(code_manager.find_commit('tag')).to eq('id')
        end
      end

      describe 'deploy_config' do
        it 'does not create arbitrary objects' do
          allow(File).to receive(:read).and_return('clusters: !ruby/object:OpenStruct {}')

          expect { code_manager.deploy_config }.to raise_error(Psych::DisallowedClass)
        end
      end

      describe 'release' do
        it 'should tag sent' do
          allow(code_manager).to receive(:update)
          allow(git).to receive(:add_tag)
          allow(git).to receive(:push)

          expect { code_manager.release('tag', 'commit') }.to_not raise_error
          expect(git).to have_received(:push).with('origin', 'refs/tags/tag').once
        end
      end

      describe 'default_branch' do
        context 'when correct response is returned' do
          it 'should return default branch' do
            allow(git).to receive(:remote_show_origin).and_return('HEAD branch: main')
            expect(code_manager.default_branch).to eq('main')
          end
        end

        context 'when invalid response is returned' do
          it 'should return default branch' do
            allow(git).to receive(:remote_show_origin).and_return('invalid')
            expect(code_manager.default_branch).to eq(nil)
          end
        end
      end
    end
  end
end
