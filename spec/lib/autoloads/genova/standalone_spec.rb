require 'rails_helper'

module Genova
  describe Standalone do
    let(:attributes) do
      {
        id: DeployJob.generate_id,
        mode: DeployJob.mode.find_value(:manual),
        type: DeployJob.type.find_value(:service),
        account: 'metaps',
        repository: 'repository',
        cluster: 'cluster',
        service: 'service'
      }
    end

    before do
      allow(described_class).to receive(:enabled?).and_return(true)
      allow(DeployJob).to receive(:collection).and_raise('MongoDB must not be used.')
      allow(Genova::RedisPool).to receive(:get).and_raise('Redis must not be used.')
      allow($stdout).to receive(:write)
    end

    describe 'deploy job' do
      it 'keeps the state in memory' do
        deploy_job = DeployJob.create!(attributes)
        deploy_job.update_status_provisioning('commit_id')
        deploy_job.update_status_deploying
        deploy_job.update!(task_definition_arn: 'task_definition_arn')
        deploy_job.update_status_complate(task_arns: ['task_arn'])

        expect(deploy_job.reload).to have_attributes(
          status: 'success',
          commit_id: 'commit_id',
          task_definition_arn: 'task_definition_arn',
          task_arns: ['task_arn']
        )
      end

      it 'generates different IDs in the same second' do
        now = Time.now
        allow(Time).to receive(:now).and_return(now)

        expect(DeployJob.generate_id).not_to eq(DeployJob.generate_id)
      end

      it 'rejects an invalid job' do
        expect { DeployJob.create!(attributes.except(:cluster)) }.to raise_error(Mongoid::Errors::Validations)
        expect(DeployJob.new(attributes.except(:cluster)).save).to be(false)
      end
    end

    describe 'workflow' do
      let(:ecs) { double(Ecs::Client) }
      let(:steps) { [{ type: 'service', cluster: 'cluster', repository: 'repository', branch: 'main', resources: ['service'] }] }

      before do
        allow(Settings).to receive(:workflows).and_return([{ name: 'name', steps: }])
        allow(Ecs::Client).to receive(:new).and_return(ecs)
      end

      it 'deploys without MongoDB, Redis and Slack' do
        allow(ecs).to receive(:deploy_service)
        expect(Slack::Interactive::Bot).not_to receive(:new)

        Deploy::Workflow::Runner.call('name', Deploy::Step::StdoutHook.new, mode: :manual)

        expect(ecs).to have_received(:deploy_service).once
      end

      it 'exits with 1 when the deployment fails' do
        allow(ecs).to receive(:deploy_service).and_raise('error')

        expect { Deploy::Workflow::Runner.call('name', Deploy::Step::StdoutHook.new, mode: :manual) }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end
    end

    describe 'service update' do
      let(:ecs_client) { double(Aws::ECS::Client) }
      let(:worker) { instance_double(::Ecs::ServiceProvisioningWorker) }

      it 'waits in the same process even if async_wait is specified' do
        allow(Aws::ECS::Client).to receive(:new).and_return(ecs_client)
        allow(ecs_client).to receive(:update_service).and_return(double(service: double(task_definition: 'arn')))
        allow(::Ecs::ServiceProvisioningWorker).to receive(:new).and_return(worker)
        expect(::Ecs::ServiceProvisioningWorker).not_to receive(:perform_async)

        deploy_job = DeployJob.create!(attributes)
        expect(worker).to receive(:monitor).with(deploy_job)

        Ecs::Deployer::Service::Client.new(deploy_job, ::Logger.new(nil), async_wait: true).update('arn')
      end
    end
  end
end
