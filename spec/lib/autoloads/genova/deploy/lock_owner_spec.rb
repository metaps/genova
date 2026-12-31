require 'rails_helper'

module Genova
  module Deploy
    describe Runner do
      let(:job) do
        DeployJob.create!(id: 'lock-owner', mode: :manual, type: :service, account: 'metaps', repository: 'repository', cluster: 'cluster', service: 'service')
      end

      before do
        DeployJob.collection.drop
        Genova::RedisPool.get.flushdb
        stub_const('Genova::Deploy::Transaction::LOCK_WAIT_INTERVAL', 1)
        allow($stdout).to receive(:write)
        Transaction.new('repository').begin
        allow(Settings.github).to receive(:deploy_lock_timeout).and_return(1)
      end

      after { Genova::RedisPool.get.flushdb }

      it 'keeps the lock of another deployment when it gives up waiting' do
        expect { Runner.new(job).run }.to raise_error(SystemExit)
        expect(job.reload.status).to eq('failure')
        expect(Transaction.new('repository').running?).to be_truthy
      end

      it 'keeps the lock of another deployment when it is interrupted while waiting' do
        allow_any_instance_of(Transaction).to receive(:sleep).and_raise(Interrupt)
        expect { Runner.new(job).run }.to raise_error(SystemExit)
        expect(job.reload.status).to eq('cancel')
        expect(Transaction.new('repository').running?).to be_truthy
      end
    end
  end
end
