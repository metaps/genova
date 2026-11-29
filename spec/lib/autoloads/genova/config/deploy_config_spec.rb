require 'rails_helper'

module Genova
  module Config
    describe DeployConfig do
      it 'rejects unsupported service platforms' do
        params = {
          clusters: [{ name: 'cluster', services: {
            web: { path: 'service.yml', containers: [{ name: 'web', build: '.' }], platform: 'linux/386' }
          } }]
        }

        expect { described_class.new(params) }.to raise_error(Exceptions::ValidationError, /platform/)
      end
    end
  end
end
