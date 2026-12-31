require 'rails_helper'

module Genova
  module Deploy
    describe Transaction do
      let(:transaction) { Genova::Deploy::Transaction.new('repository_name') }
      let(:lock_key) { "trans_#{Settings.github.account}:repository_name" }

      before do
        stub_const('Genova::Deploy::Transaction::LOCK_WAIT_INTERVAL', 1)
        allow(Settings.github).to receive(:deploy_lock_timeout).and_return(1)
        Genova::RedisPool.get.flushdb
      end

      after { Genova::RedisPool.get.del(lock_key) }

      describe '#begin' do
        it 'should start a transaction' do
          expect(transaction.begin).to be_truthy
        end

        it 'should handle transaction conflict' do
          Genova::RedisPool.get.set(lock_key, 'other')

          expect { transaction.begin }.to raise_error(Genova::Exceptions::DeployLockError)
        end
      end

      describe '#running?' do
        it 'should return false when no transaction is running' do
          expect(transaction.running?).to be_falsey
        end

        it 'should return true when a transaction is running' do
          transaction.begin
          expect(transaction.running?).to be_truthy
        end
      end

      describe '#commit' do
        it 'releases its own lock' do
          transaction.begin
          transaction.commit

          expect(transaction.running?).to be_falsey
        end

        it 'keeps a lock that another deployment acquired after its own lock expired' do
          transaction.begin
          Genova::RedisPool.get.del(lock_key)
          other = Genova::Deploy::Transaction.new('repository_name')
          other.begin

          transaction.commit
          expect(other.running?).to be_truthy

          other.commit
          expect(other.running?).to be_falsey
        end
      end

      describe '#cancel' do
        it 'releases the lock of another deployment' do
          Genova::Deploy::Transaction.new('repository_name').begin
          transaction.cancel

          expect(transaction.running?).to be_falsey
        end
      end
    end
  end
end
