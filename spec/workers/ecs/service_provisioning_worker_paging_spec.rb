require 'rails_helper'

module Ecs
  describe ServiceProvisioningWorker do
    describe 'monitor with more than 100 tasks' do
      let(:deploy_job) do
        DeployJob.create!(
          id: DeployJob.generate_id,
          mode: DeployJob.mode.find_value(:manual),
          type: DeployJob.type.find_value(:service),
          account: 'account',
          repository: 'repository',
          cluster: 'cluster',
          service: 'service',
          task_definition_arn: 'new_task_definition_arn'
        )
      end
      let(:running) { Array.new(101) { |i| ["running-#{i}", 'new_task_definition_arn'] }.to_h }
      let(:stopped) { {} }
      let(:stopped_reason) { 'reason of' }
      let(:ecs) { Aws::ECS::Client.new(stub_responses: true, region: 'ap-northeast-1') }

      before do
        DeployJob.collection.drop
        allow($stdout).to receive(:write)
        allow(Settings.ecs).to receive(:wait_timeout).and_return(0.3)
        allow(Settings.ecs).to receive(:polling_interval).and_return(0.1)
        allow(Aws::ECS::Client).to receive(:new).and_return(ecs)

        ecs.stub_responses(:describe_services, services: [{ desired_count: 101 }])
        ecs.stub_responses(:list_tasks, lambda { |context|
          arns = (context.params[:desired_status] == 'STOPPED' ? stopped : running).keys
          from = context.params[:next_token].to_i
          { task_arns: arns[from, 100] || [], next_token: from + 100 < arns.size ? (from + 100).to_s : nil }
        })
        ecs.stub_responses(:describe_tasks, lambda { |context|
          arns = context.params[:tasks]
          next 'InvalidParameterException' unless arns.size.between?(1, 100)

          { tasks: arns.map { |arn| { task_arn: arn, task_definition_arn: running.merge(stopped)[arn], last_status: 'RUNNING', stopped_reason: "#{stopped_reason} #{arn}" } } }
        })
      end

      it 'completes when all tasks have been replaced' do
        described_class.new.monitor(deploy_job)
        expect(deploy_job.reload).to have_attributes(status: 'success', task_arns: running.keys)
      end

      it 'follows a change of the desired count during the update' do
        ecs.stub_responses(:describe_services, [{ services: [{ desired_count: 100 }] }, { services: [{ desired_count: 101 }] }])

        described_class.new.monitor(deploy_job)
        expect(deploy_job.reload.status).to eq('success')
      end

      context 'when an old task is on the second page' do
        let(:running) { Array.new(102) { |i| ["running-#{i}", i == 101 ? 'old_task_definition_arn' : 'new_task_definition_arn'] }.to_h }

        it 'does not complete' do
          expect { described_class.new.monitor(deploy_job) }.to raise_error(Genova::Exceptions::DeployTimeoutError)
        end
      end

      context 'when the failed task is on the second page of the stopped tasks' do
        let(:stopped) { Array.new(101) { |i| ["stopped-#{i}", i == 100 ? 'new_task_definition_arn' : 'old_task_definition_arn'] }.to_h }

        it 'raises the reason' do
          expect { described_class.new.monitor(deploy_job) }.to raise_error(Genova::Exceptions::TaskStoppedError, 'reason of stopped-100')
        end
      end

      context 'when a new task is stopped by a scale-in' do
        let(:stopped) { { 'stopped-0' => 'new_task_definition_arn' } }
        let(:stopped_reason) { 'Scaling activity initiated by (deployment ecs-svc/1)' }

        it 'completes' do
          described_class.new.monitor(deploy_job)
          expect(deploy_job.reload.status).to eq('success')
        end
      end

      context 'when a new task fails the health checks' do
        let(:stopped) { { 'stopped-0' => 'new_task_definition_arn' } }
        let(:stopped_reason) { 'Task failed ELB health checks in (target-group arn)' }

        it 'raises the reason' do
          expect { described_class.new.monitor(deploy_job) }.to raise_error(Genova::Exceptions::TaskStoppedError, /health checks/)
        end
      end
    end
  end
end
