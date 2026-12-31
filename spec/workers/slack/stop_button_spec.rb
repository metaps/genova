require 'rails_helper'

RSpec.describe 'Slack stop button' do
  let(:web_client) { instance_double(Slack::Web::Client) }
  let(:posted) { [] }

  before do
    DeployJob.collection.drop
    Genova::RedisPool.get.flushdb
    allow(Slack::Web::Client).to receive(:new).and_return(web_client)
    allow(web_client).to receive(:chat_postMessage) do |data|
      posted << data.to_json
      double(ts: "1.#{posted.size}")
    end
    allow(web_client).to receive(:chat_delete)
    allow(Genova::Ecs::Client).to receive(:new).and_return(ecs)
  end

  let(:ecs) { double(Genova::Ecs::Client) }
  let(:id) { '1000.0' }
  let(:store) do
    allow(Genova::Slack::Client).to receive(:get).and_return(ok: true, user: { name: 'user' })
    Genova::Slack::SessionStore.start!(id, 'U1')
    Genova::Slack::SessionStore.load(id)
  end

  def single
    store.merge({ repository: 'repository', cluster: 'cluster', type: 'service', service: 'service', branch: 'develop' })
    Slack::DeployWorker.new.perform(id)
  end

  def workflow
    allow(Settings).to receive(:workflows).and_return([{ name: 'release', steps: [{ repository: 'repository', branch: 'develop', cluster: 'cluster', type: 'service', resources: ['service'] }] }])
    store.merge({ name: 'release' })
    Slack::WorkflowDeployWorker.new.perform(id)
  end

  %i[single workflow].each do |kind|
    it "keeps the confirmation of a cancellation (#{kind})" do
      allow(ecs).to receive(:deploy_service).and_raise(Interrupt)

      expect { send(kind) }.to raise_error(Interrupt)
      expect(DeployJob.last.status).to eq('cancel')
      expect(web_client).not_to have_received(:chat_delete)
    end

    it "deletes the button and reports the deployment error (#{kind})" do
      allow(ecs).to receive(:deploy_service).and_raise(Genova::Exceptions::ImageBuildError, 'build failed')

      expect { send(kind) }.to raise_error(Genova::Exceptions::ImageBuildError)
      expect(web_client).to have_received(:chat_delete).once
      expect(posted.last).to include('build failed')
    end

    it "reports the deployment error even if the button cannot be deleted (#{kind})" do
      allow(ecs).to receive(:deploy_service).and_raise(Genova::Exceptions::ImageBuildError, 'build failed')
      allow(web_client).to receive(:chat_delete).and_raise(Slack::Web::Api::Errors::MessageNotFound, 'message_not_found')

      expect { send(kind) }.to raise_error(Genova::Exceptions::ImageBuildError)
      expect(posted.last).to include('build failed')
    end
  end
end
