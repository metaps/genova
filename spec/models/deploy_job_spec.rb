require 'rails_helper'
require 'securerandom'

RSpec.describe DeployJob, type: :model do
  describe 'jobs that skip deployment' do
    let(:params) do
      { mode: :manual, type: :service, account: Settings.github.account,
        repository: 'repository', cluster: 'cluster', service: 'api', branch: 'develop', status: :success }
    end

    before { DeployJob.collection.drop }

    it 'keeps the last actual deployment when a newer job succeeds with deployment skipped' do
      deployed = DeployJob.create!(params.merge(id: 'deployed', created_at: 2.minutes.ago))
      # Simulate records created before the skip_deploy field was added.
      DeployJob.collection.find('_id' => deployed.id).update_one('$unset' => { 'skip_deploy' => '' })
      DeployJob.create!(params.merge(id: 'built', created_at: 1.minute.ago, skip_deploy: true))

      expect(DeployJob.latest_deployments['cluster'].map { |item| item[:id] }).to eq(['deployed'])
    end

    it 'does not list a target whose deployment was skipped' do
      DeployJob.create!(params.merge(id: 'built', skip_deploy: true))

      expect(DeployJob.latest_deployments).to eq({})
    end

    it 'never creates Git deployment tags when deployment is skipped' do
      job = DeployJob.create!(params.merge(id: 'built', skip_deploy: true))
      allow(Settings.github).to receive(:deployment_tag).and_return(true)
      expect(Genova::CodeManager::Git).not_to receive(:new)

      job.finished

      expect(job.reload.deployment_tag).to be_nil
    end
  end

  describe '#finished' do
    let(:code_manager) { instance_double(Genova::CodeManager::Git) }
    let(:job) do
      described_class.create!(id: 'tagged', mode: :manual, type: :service, account: 'metaps', repository: 'repository',
                              cluster: 'cluster', branch: 'main', commit_id: 'commit', status: :success)
    end

    before do
      described_class.collection.drop
      allow($stdout).to receive(:write)
      allow(Settings.github).to receive(:deployment_tag).and_return(true)
      allow(Genova::CodeManager::Git).to receive(:new).and_return(code_manager)
    end

    it 'records the pushed tag' do
      expect(code_manager).to receive(:release).with('build-tagged', 'commit')

      job.finished

      expect(job.reload.deployment_tag).to eq('build-tagged')
    end

    it 'does not fail when the tag cannot be pushed' do
      allow(code_manager).to receive(:release).and_raise(Git::Error, 'rejected')

      expect { job.finished }.not_to raise_error
      expect(job.reload).to have_attributes(status: 'success', deployment_tag: nil)
    end
  end

  describe '#executor_name' do
    it 'shows the CLI login user' do
      expect(DeployJob.new(mode: :manual, linux_user_name: 'alice').executor_name).to eq('alice')
    end

    it 'shows the Slack user for Slack deployments' do
      job = DeployJob.new(mode: :slack, slack_user_name: 'slack-alice', linux_user_name: 'alice')

      expect(job.executor_name).to eq('slack-alice')
    end

    it 'shows unknown for an existing CLI record without the field' do
      job = Mongoid::Factory.from_db(DeployJob, { '_id' => 'legacy', 'mode' => 'manual' })

      expect(job.linux_user_name).to be_nil
      expect(job.executor_name).to eq('unknown')
    end

    it 'keeps existing Slack records readable without the new field' do
      job = Mongoid::Factory.from_db(DeployJob, { '_id' => 'legacy', 'mode' => 'slack', 'slack_user_name' => 'alice' })

      expect(job.executor_name).to eq('alice')
    end
  end

  describe 'note' do
    let(:base_params) do
      {
        id: SecureRandom.uuid,
        mode: DeployJob.mode.find_value(:manual),
        type: DeployJob.type.find_value(:service),
        account: Settings.github.account,
        repository: 'repository',
        cluster: 'cluster'
      }
    end

    it 'truncates note before validation' do
      deploy_job = DeployJob.create!(base_params.merge(note: 'a' * (DeployJob::NOTE_MAX_LENGTH + 1)))

      expect(deploy_job.note.length).to eq(DeployJob::NOTE_MAX_LENGTH)
    end

    it 'keeps note within max length valid' do
      deploy_job = DeployJob.new(base_params.merge(note: 'a' * DeployJob::NOTE_MAX_LENGTH))

      expect(deploy_job).to be_valid
    end

    context 'when note is required' do
      before do
        allow(Settings.deploy).to receive(:note_required).and_return(true)
      end

      it 'is invalid when note is blank' do
        deploy_job = DeployJob.new(base_params)

        expect(deploy_job).not_to be_valid
        expect(deploy_job.errors[:note]).to include("can't be blank")
      end

      it 'is valid when note is present' do
        deploy_job = DeployJob.new(base_params.merge(note: 'note'))

        expect(deploy_job).to be_valid
      end

      it 'does not require a note for automatic deployments' do
        deploy_job = DeployJob.new(base_params.merge(mode: DeployJob.mode.find_value(:auto)))

        expect(deploy_job).to be_valid
      end

      %i[manual slack].each do |mode|
        it "allows status updates for an existing #{mode} deployment without a note" do
          allow(Settings.deploy).to receive(:note_required).and_return(false)
          deploy_job = DeployJob.create!(base_params.merge(mode: DeployJob.mode.find_value(mode), status: :initial))
          allow(Settings.deploy).to receive(:note_required).and_return(true)

          deploy_job.update!(status: :deploying)

          expect(deploy_job.reload.status).to eq(DeployJob.status.find_value(:deploying))
          expect(deploy_job.note).to be_nil
        end
      end
    end
  end
end
