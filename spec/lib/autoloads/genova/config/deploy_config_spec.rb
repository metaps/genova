require 'rails_helper'

module Genova
  module Config
    describe DeployConfig do
      {
        'services' => ->(config) { { services: { web: config } } },
        'run tasks' => ->(config) { { run_tasks: { migration: config } } },
        'scheduled task targets' => lambda { |config|
          { scheduled_tasks: [{ rule: 'nightly', expression: 'rate(1 day)', targets: [config.merge(name: 'batch')] }] }
        }
      }.each do |target_type, cluster_config|
        context "for #{target_type}" do
          let(:target) { { path: 'task.yml', containers: [{ name: 'web', build: '.' }] } }

          %w[linux/amd64 linux/arm64].each do |platform|
            it "accepts #{platform}" do
              config = cluster_config.call(target.merge(platform: platform))
              expect { described_class.new(clusters: [config.merge(name: 'cluster')]) }.not_to raise_error
            end
          end

          it 'rejects unsupported platforms' do
            config = cluster_config.call(target.merge(platform: 'linux/386'))
            expect { described_class.new(clusters: [config.merge(name: 'cluster')]) }.to raise_error(Exceptions::ValidationError, /platform/)
          end
        end
      end
    end
  end
end
