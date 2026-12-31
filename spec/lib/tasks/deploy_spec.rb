require 'spec_helper'
require 'thor'
require_relative '../../../lib/tasks/deploy'

RSpec.describe GenovaCli::Deploy do
  describe '#linux_user_name' do
    let(:cli) { described_class.new }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('GENOVA_DEPLOY_USER').and_return(env_user)
    end

    context 'when the host login user is provided' do
      let(:env_user) { 'host-alice' }

      it 'returns and caches the provided user' do
        expect(cli.linux_user_name).to eq('host-alice')
        expect(cli.linux_user_name).to eq('host-alice')
        expect(ENV).to have_received(:[]).with('GENOVA_DEPLOY_USER').once
      end
    end

    context 'when the provided user has surrounding whitespace' do
      let(:env_user) { " host-alice\n" }

      it 'strips surrounding whitespace' do
        expect(cli.linux_user_name).to eq('host-alice')
      end
    end

    [nil, '', " \n"].each do |value|
      context "when GENOVA_DEPLOY_USER is #{value.inspect}" do
        let(:env_user) { value }

        it 'returns unknown' do
          expect(cli.linux_user_name).to eq('unknown')
        end
      end
    end
  end
end
