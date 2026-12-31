require 'rails_helper'

module Genova
  module Slack
    module Interactive
      describe Bot do
        let(:bot) { Genova::Slack::Interactive::Bot.new }
        let(:client) { double(::Slack::Web::Client) }

        before do
          allow(::Slack::Web::Client).to receive(:new).and_return(client)
          allow(client).to receive(:chat_postMessage)
        end

        describe 'send_message' do
          it 'should not error' do
            expect { bot.send_message('message') }.not_to raise_error
          end
        end

        describe 'start_deploy' do
          let(:posted) { [] }

          before do
            allow(client).to receive(:chat_postMessage) { |params| posted << params }
          end

          def fields(deploy_job)
            bot.start_deploy(deploy_job:)
            posted.last[:blocks][1][:fields].map { |field| field[:text] }
          end

          it 'should show the deployed branch' do
            deploy_job = DeployJob.new(
              type: DeployJob.type.find_value(:service),
              repository: 'repository',
              branch: 'branch',
              cluster: 'cluster',
              service: 'service'
            )

            expect(fields(deploy_job).first).to include('*Branch:*', 'branch', 'tree/branch')
          end

          it 'should show the deployed tag' do
            deploy_job = DeployJob.new(
              type: DeployJob.type.find_value(:service),
              repository: 'repository',
              tag: 'tag',
              cluster: 'cluster',
              service: 'service'
            )

            expect(fields(deploy_job).first).to include('*Tag:*', 'releases/tag/tag')
          end

          it 'should not show a field when neither is set' do
            deploy_job = DeployJob.new(
              type: DeployJob.type.find_value(:service),
              repository: 'repository',
              cluster: 'cluster',
              service: 'service'
            )

            expect(fields(deploy_job).first).to include('*Cluster:*')
          end
        end

        describe 'ask_history' do
          let(:array) { double(Array) }

          it 'should not error' do
            allow(array).to receive(:empty?).and_return(false)
            allow(BlockKit::ElementObject).to receive(:history_options).and_return(array)

            expect { bot.ask_history({}) }.not_to raise_error
          end
        end

        describe 'ask_repository' do
          let(:array) { double(Array) }

          it 'should not error' do
            allow(BlockKit::ElementObject).to receive(:repository_options).and_return([array])

            expect { bot.ask_repository({}) }.not_to raise_error
          end
        end

        describe 'ask_branch' do
          let(:array) { double(Array) }

          it 'should not error' do
            allow(array).to receive(:size).and_return(1)
            allow(BlockKit::ElementObject).to receive(:branch_options)
            allow(BlockKit::ElementObject).to receive(:tag_options).and_return(array)

            expect { bot.ask_branch({}) }.not_to raise_error
          end
        end

        describe 'ask_cluster' do
          let(:array) { double(Array) }

          it 'should not error' do
            allow(array).to receive(:empty?).and_return(false)
            allow(BlockKit::ElementObject).to receive(:cluster_options).and_return(array)

            expect { bot.ask_cluster({}) }.not_to raise_error
          end
        end

        describe 'ask_target' do
          let(:array) { double(Array) }

          it 'should not error' do
            allow(array).to receive(:empty?).and_return(false)
            allow(array).to receive(:size).and_return(1)
            allow(BlockKit::ElementObject).to receive(:run_task_options).and_return(array)
            allow(BlockKit::ElementObject).to receive(:service_options).and_return(array)
            allow(BlockKit::ElementObject).to receive(:scheduled_task_options).and_return(array)

            expect { bot.ask_target({}) }.not_to raise_error
          end
        end

        describe 'ask_confirm_deploy' do
          let(:params) do
            {
              service: 'service'
            }
          end
          let(:code_manager) { double(Genova::CodeManager::Git) }
          let(:ecs_client) { double(Aws::ECS::Client) }
          let(:describe_services_response) { double(Aws::ECS::Types::DescribeServicesResponse) }
          let(:service) { double(Aws::ECS::Types::Service) }
          let(:describe_task_definition_response) { double(Aws::ECS::Types::DescribeTaskDefinitionResponse) }

          before do
            allow(code_manager).to receive(:origin_last_commit).and_return('xxx')
            allow(code_manager).to receive(:find_commit).and_return('yyy')
            allow(Genova::CodeManager::Git).to receive(:new).and_return(code_manager)
            allow(Aws::ECS::Client).to receive(:new).and_return(ecs_client)
            allow(describe_services_response).to receive(:services).and_return([service])
            allow(ecs_client).to receive(:describe_services).and_return(describe_services_response)
            allow(service).to receive(:task_definition)
            allow(describe_task_definition_response).to receive(:[]).with(:tags).and_return([{ key: 'genova.build' }])
            allow(ecs_client).to receive(:describe_task_definition).and_return(describe_task_definition_response)
          end

          it 'should not error' do
            expect { bot.ask_confirm_deploy(params, show_target: true) }.not_to raise_error
          end

          it 'uses multiline note input when note is absent' do
            expect(client).to receive(:chat_postMessage) do |data|
              note_block = data[:blocks].find { |block| block[:block_id] == 'deploy_note' }
              expect(note_block[:element][:multiline]).to eq(true)
              expect(note_block[:optional]).to eq(true)
            end

            bot.ask_confirm_deploy(params, show_target: false)
          end

          context 'when note is required' do
            before do
              allow(Settings.deploy).to receive(:note_required).and_return(true)
            end

            it 'uses a required note input' do
              expect(client).to receive(:chat_postMessage) do |data|
                note_block = data[:blocks].find { |block| block[:block_id] == 'deploy_note' }
                expect(note_block[:label][:text]).to eq('Note')
                expect(note_block[:optional]).to eq(false)
              end

              bot.ask_confirm_deploy(params, show_target: false)
            end
          end

          it 'uses full-width section when note is present' do
            expect(client).to receive(:chat_postMessage) do |data|
              note_block = data[:blocks].find do |block|
                block[:type] == 'section' && block.dig(:text, :text)&.include?('*Note:*')
              end
              expect(note_block[:fields]).to be_nil
              expect(note_block.dig(:text, :text)).to include("line1\nline2")
            end

            bot.ask_confirm_deploy(params.merge(note: "line1\nline2"), show_target: false)
          end
        end

        describe 'ask_confirm_workflow_deploy' do
          let(:posted) { [] }

          before do
            allow(client).to receive(:chat_postMessage) { |params| posted << params }
            allow(Genova::CodeManager::Git).to receive(:new).and_return(double(origin_branches: ['branch']))
            allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('repository-alias').and_return(name: 'repository', alias: 'repository-alias')
            allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('unknown-alias').and_return(nil)
            allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('repository').and_return(nil)
          end

          def step(alias_name)
            { repository: 'repository', alias: alias_name, branch: 'branch', cluster: 'cluster', type: 'service', resources: ['resource'] }
          end

          def ask(steps)
            allow(Settings).to receive(:workflows).and_return([{ name: 'workflow', steps: }])
            bot.ask_confirm_workflow_deploy(name: 'workflow')
          end

          it 'should show alias as repository' do
            ask([step('repository-alias')])

            expect(posted.last[:blocks].to_s).to include('repository-alias')
          end

          it 'should raise error before asking when an alias is unusable' do
            expect { ask([step('repository-alias'), step('unknown-alias')]) }
              .to raise_error(Genova::Exceptions::ValidationError, /Alias is undefined/)
            expect(posted).to be_empty
          end

          def branch_select(block_index)
            posted.last[:blocks].select { |block| block[:block_id].to_s.start_with?(Genova::Slack::RequestHandler::WORKFLOW_BRANCH_BLOCK_PREFIX) }[block_index]
          end

          it 'should select a numeric branch defined in settings as a string' do
            ask([step(nil).merge(branch: 2026)])

            expect(branch_select(0).dig(:element, :initial_option, :value)).to eq('2026')
          end

          it 'should leave a branch too long to be an option unselected' do
            ask([step(nil).merge(branch: 'a' * 151)])

            expect(branch_select(0)[:element]).not_to have_key(:initial_option)
            expect(branch_select(0).to_s).not_to include('a' * 151)
          end

          it 'should raise error before asking when the workflow exceeds the block limit' do
            expect { ask(Array.new(24) { step(nil) }) }
              .to raise_error(Genova::Exceptions::ValidationError, /too many steps/)
            expect(posted).to be_empty
          end

          it 'should ask when the workflow fits in the block limit' do
            ask(Array.new(23) { step(nil) })

            expect(posted.last[:blocks].size).to eq(Genova::Slack::Interactive::Bot::MAX_MESSAGE_BLOCKS)
          end
        end

        describe 'detect_auto_deploy' do
          let(:params) do
            {
              account: 'account',
              repository: 'repository',
              branch: 'branch',
              commit_url: 'commit_url',
              author: 'author',
              cluster: 'cluster',
              services: ['service']
            }
          end

          it 'should not error' do
            expect { bot.detect_auto_deploy(params) }.not_to raise_error
          end
        end

        describe 'detect_slack_deploy' do
          let(:deploy_job) { double(DeployJob) }

          it 'should not error' do
            allow(deploy_job).to receive(:id)
            allow(deploy_job).to receive(:repository)
            allow(deploy_job).to receive(:account)
            allow(deploy_job).to receive(:branch)
            allow(deploy_job).to receive(:tag)
            allow(deploy_job).to receive(:cluster)
            allow(deploy_job).to receive(:service)
            allow(deploy_job).to receive(:scheduled_task_rule)

            expect { bot.detect_slack_deploy(deploy_job:) }.not_to raise_error
          end
        end

        describe 'complete_deploy' do
          let(:deploy_job) { double(DeployJob) }

          it 'should not error' do
            allow(deploy_job).to receive(:mode)
            allow(deploy_job).to receive(:tag)
            allow(deploy_job).to receive(:account)
            allow(deploy_job).to receive(:repository)
            allow(deploy_job).to receive(:slack_user_id)
            allow(deploy_job).to receive(:task_definition_arn).and_return('task_definition_arn')
            allow(deploy_job).to receive(:task_arns).and_return(['task_arn'])
            allow(deploy_job).to receive(:status)

            expect { bot.complete_deploy(deploy_job:) }.not_to raise_error
          end

          {
            'deploying' => 'Service update has started. An error will be reported here if it fails.',
            'success' => 'Deployment is complete.'
          }.each do |status, message|
            it "shows only the message for the #{status} status" do
              posted = nil
              allow(client).to receive(:chat_postMessage) { |data| posted = data.to_json }

              bot.complete_deploy(deploy_job: DeployJob.new(mode: :auto, status:, repository: 'repository', task_definition_arn: 'arn'))

              expect(posted.scan(/Service update has started[^"]*|Deployment is complete\./)).to eq([message])
            end
          end
        end

        describe 'complete_steps' do
          it 'does not report completion while an update is in progress' do
            posted = []
            allow(client).to receive(:chat_postMessage) { |data| posted << data.to_json }

            bot.complete_steps(user: 'user', pending: true)
            bot.complete_steps(user: 'user', pending: false)

            expect(posted[0]).to include('still in progress')
            expect(posted[1]).to include('All deployments are complete.')
          end
        end

        describe 'error' do
          it 'should not error' do
            expect { bot.error(error: Genova::Exceptions::Error.new) }.not_to raise_error
          end
        end
      end
    end
  end
end
