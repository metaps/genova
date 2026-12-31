require 'rails_helper'

module Genova
  module Deploy
    module Step
      describe Runner do
        describe 'call' do
          let(:chat) { double(::Slack::Web::Api::Endpoints::Chat) }
          let(:bot) { double(Slack::Interactive::Bot) }
          let(:runner) { double(Genova::Deploy::Runner) }
          let(:steps) do
            [
              {
                type:,
                resources:,
                cluster: 'cluster',
                repository: 'repository',
                branch: 'branch'
              }
            ]
          end

          before do
            DeployJob.collection.drop

            allow(chat).to receive(:ts)
            allow(bot).to receive(:show_stop_button).and_return(chat)
            allow(bot).to receive(:delete_stop_button)
            allow(Slack::Interactive::Bot).to receive(:new).and_return(bot)

            allow(runner).to receive(:run)
            allow(Genova::Deploy::Runner).to receive(:new).and_return(runner)
          end

          context 'when update service' do
            let(:type) { 'service' }
            let(:resources) { ['resource'] }

            it 'deploys a CLI workflow without posting to Slack' do
              expect(Slack::Interactive::Bot).not_to receive(:new)
              expect(runner).to receive(:run)

              Runner.call(steps, StdoutHook.new, mode: :manual)
            end

            it 'posts and removes the stop button when a Slack thread is present' do
              callback = instance_double(SlackHook, start_step: nil, start_deploy: nil, complete_deploy: nil, complete_steps: nil)
              allow(chat).to receive(:ts).and_return('123.002')
              expect(Slack::Interactive::Bot).to receive(:new).with(parent_message_ts: '123.001').and_return(bot)
              expect(bot).to receive(:show_stop_button).ordered.and_return(chat)
              expect(runner).to receive(:run).ordered
              expect(bot).to receive(:delete_stop_button).with('123.002', instance_of(DeployJob)).ordered

              Runner.call(steps, callback, mode: :slack, slack_timestamp: '123.001')
            end

            it 'removes the stop button and does not start the next step when the deployment fails' do
              callback = instance_double(SlackHook, start_step: nil, start_deploy: nil)
              allow(chat).to receive(:ts).and_return('123.002')
              allow(runner).to receive(:run).and_raise(Exceptions::DeployTimeoutError)

              expect { Runner.call(steps * 2, callback, mode: :slack, slack_timestamp: '123.001') }.to raise_error(Exceptions::DeployTimeoutError)
              expect(bot).to have_received(:delete_stop_button).with('123.002', instance_of(DeployJob)).once
              expect(callback).to have_received(:start_step).once
            end

            it 'reports whether an update is still in progress after the last step' do
              callback = instance_double(SlackHook, start_step: nil, start_deploy: nil, complete_deploy: nil, complete_steps: nil)
              Runner.call(steps, callback, mode: :auto)
              expect(callback).to have_received(:complete_steps).with(hash_including(pending: false))

              allow(DeployJob).to receive(:generate_id).and_return('pending')
              allow(Genova::Deploy::Runner).to receive(:new) do |job, _|
                double(run: job.update_status_deploying)
              end
              Runner.call(steps, callback, mode: :auto)
              expect(callback).to have_received(:complete_steps).with(hash_including(pending: true))
            end

            it 'does not report an update that finished during a later step as in progress' do
              callback = instance_double(SlackHook, start_step: nil, start_deploy: nil, complete_deploy: nil, complete_steps: nil)
              allow(DeployJob).to receive(:generate_id).and_return('first', 'second')
              allow(Genova::Deploy::Runner).to receive(:new) do |job, _|
                job.id == 'first' ? job.update_status_deploying : DeployJob.find('first').update(status: :success)
                runner
              end

              Runner.call(steps * 2, callback, mode: :auto)
              expect(callback).to have_received(:complete_steps).with(hash_including(pending: false))
            end

            it 'stores note in deploy job' do
              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym, note: 'note')

              expect(DeployJob.last.note).to eq('note')
            end

            it 'stores the CLI login user in the workflow deployment' do
              Runner.call(steps, StdoutHook.new, mode: :manual, linux_user_name: 'alice')

              expect(DeployJob.last.linux_user_name).to eq('alice')
            end

            it 'truncates too long note before storing in deploy job' do
              Runner.call(
                steps,
                StdoutHook.new,
                mode: DeployJob.mode.find_value(:manual).to_sym,
                note: 'a' * (DeployJob::NOTE_MAX_LENGTH + 1)
              )

              expect(DeployJob.last.note.length).to eq(DeployJob::NOTE_MAX_LENGTH)
            end
          end

          context 'when repository has alias' do
            let(:type) { 'service' }
            let(:resources) { ['resource'] }
            let(:steps) do
              [
                {
                  type:,
                  resources:,
                  cluster: 'cluster',
                  repository: 'repository-alias',
                  branch: 'branch'
                }
              ]
            end

            before do
              allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('repository-alias').and_return(
                name: 'repository',
                base_path: './base_path',
                alias: 'repository-alias'
              )
            end

            it 'resolves real repository name and stores alias in deploy job' do
              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym)

              expect(DeployJob.last.repository).to eq('repository')
              expect(DeployJob.last.alias).to eq('repository-alias')
            end
          end

          context 'when step has alias' do
            let(:type) { 'service' }
            let(:resources) { ['resource'] }
            let(:steps) do
              [
                {
                  type:,
                  resources:,
                  cluster: 'cluster',
                  repository: 'repository',
                  alias: 'repository-alias',
                  branch: 'branch'
                }
              ]
            end

            before do
              allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('repository-alias').and_return(
                name: 'repository',
                base_path: './base_path',
                alias: 'repository-alias'
              )
            end

            it 'resolves repository settings by alias' do
              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym)

              expect(DeployJob.last.repository).to eq('repository')
              expect(DeployJob.last.alias).to eq('repository-alias')
            end

            it 'raises error before deploying any step when a later alias is unusable' do
              broken = steps + [steps[0].merge(alias: 'unknown-alias')]
              allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('unknown-alias').and_return(nil)

              expect { Runner.call(broken, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym) }
                .to raise_error(Genova::Exceptions::ValidationError, /Alias is undefined/)
              expect(DeployJob.count).to eq(0)
            end

            it 'gives priority to repository option supplied by auto deploy' do
              allow(Genova::Config::SettingsHelper).to receive(:find_repository).with('other-repository').and_return(nil)

              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:auto).to_sym, repository: 'other-repository')

              expect(DeployJob.last.repository).to eq('other-repository')
              expect(DeployJob.last.alias).to be_nil
            end
          end

          context 'when branch is overridden' do
            let(:type) { 'service' }
            let(:resources) { ['resource'] }
            let(:steps) do
              [
                {
                  type:,
                  resources:,
                  cluster: 'cluster',
                  repository: 'repository',
                  branch: 'branch'
                },
                {
                  type:,
                  resources:,
                  cluster: 'cluster',
                  repository: 'repository',
                  branch: 'branch'
                }
              ]
            end

            before do
              # `DeployJob.generate_id` is generated per second, so it is duplicated when deploying continuously in a spec.
              ids = (1..steps.size).map { |i| "#{DeployJob.generate_id}-#{i}" }
              allow(DeployJob).to receive(:generate_id).and_return(*ids)
            end

            it 'overrides branch of specified step only' do
              Runner.call(
                steps,
                StdoutHook.new,
                mode: DeployJob.mode.find_value(:manual).to_sym,
                branches: [{ step: 2, branch: 'override' }]
              )

              expect(DeployJob.asc(:id).pluck(:branch)).to eq(%w[branch override])
            end

            it 'falls back to the configured branch when the override is blank' do
              Runner.call(
                steps,
                StdoutHook.new,
                mode: DeployJob.mode.find_value(:manual).to_sym,
                branches: [{ step: 2, branch: nil }]
              )

              expect(DeployJob.asc(:id).pluck(:branch)).to eq(%w[branch branch])
            end

            it 'deploys a numeric branch defined in settings as a string' do
              steps[0][:branch] = 2026

              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym)

              expect(DeployJob.asc(:id).pluck(:branch)).to eq(%w[2026 branch])
            end

            it 'deploys the tag instead of the configured branches' do
              Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym, tag: 'v1')

              expect(DeployJob.asc(:id).pluck(:branch, :tag)).to eq([[nil, 'v1'], [nil, 'v1']])
            end

            it 'gives priority to branch option' do
              Runner.call(
                steps,
                StdoutHook.new,
                mode: DeployJob.mode.find_value(:manual).to_sym,
                branch: 'priority',
                branches: [{ step: 2, branch: 'override' }]
              )

              expect(DeployJob.where(branch: 'priority').count).to eq(2)
            end
          end

          context 'when building a workflow without deploying' do
            let(:type) { 'service' }
            let(:resources) { ['resource'] }
            let(:steps) do
              [
                { type: 'service', resources: ['api'], cluster: 'cluster', repository: 'repository', branch: 'develop' },
                { type: 'run_task', resources: ['migration'], cluster: 'cluster', repository: 'repository', branch: 'develop' },
                { type: 'scheduled_task', resources: ['rule:target'], cluster: 'cluster', repository: 'repository', branch: 'develop' }
              ]
            end

            it 'marks every job to skip deployment and forwards build options' do
              allow(DeployJob).to receive(:generate_id) { SecureRandom.uuid }
              expect(Genova::Deploy::Runner).to receive(:new).exactly(3).times do |job, options|
                expect(job.skip_deploy?).to be(true)
                expect(options[:no_cache]).to be(true)
                runner
              end

              Runner.call(steps, StdoutHook.new, mode: :manual, skip_deploy: true, no_cache: true)

              expect(DeployJob.count).to eq(3)
              expect(DeployJob.all.map(&:skip_deploy?)).to all(be(true))
            end
          end

          context 'when update run task' do
            let(:type) { 'run_task' }
            let(:resources) { ['resource'] }

            it 'should not error' do
              expect { Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym) }.to_not raise_error
            end
          end

          context 'when update scheduled task' do
            let(:type) { 'scheduled_task' }
            let(:resources) { ['resource1:resource2'] }

            it 'should not error' do
              expect { Runner.call(steps, StdoutHook.new, mode: DeployJob.mode.find_value(:manual).to_sym) }.to_not raise_error
            end
          end
        end
      end
    end
  end
end
