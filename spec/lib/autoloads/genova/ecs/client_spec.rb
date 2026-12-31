require 'rails_helper'

module Genova
  module Ecs
    describe Client do
      describe 'deploy_service' do
        let(:deploy_job) do
          DeployJob.create!(
            id: DeployJob.generate_id,
            mode: DeployJob.mode.find_value(:manual),
            type: DeployJob.type.find_value(:service),
            account: Settings.github.account,
            repository: 'repository',
            cluster: 'cluster'
          )
        end
        let(:code_manager) { double(CodeManager::Git) }
        let(:client) { Ecs::Client.new(deploy_job, {}, ::Logger.new($stdout)) }
        let(:docker_client) { double(Genova::Docker::Client) }
        let(:ecr_client) { double(Ecr::Client) }
        let(:deploy_config) { double(Genova::Config::DeployConfig) }

        let(:task_definition) { double(Aws::ECS::Types::TaskDefinition) }
        let(:task_client) { double(Ecs::Task::Client) }

        before do
          DeployJob.collection.drop

          allow(docker_client).to receive(:build_image).and_return(0.0)
          allow(Genova::Docker::Client).to receive(:new).and_return(docker_client)

          allow(deploy_config).to receive(:find_service).and_return({})

          allow(code_manager).to receive(:deploy_config).and_return(deploy_config)
          allow(code_manager).to receive(:task_definition_config_path).and_return('task_definition_path')
          allow(code_manager).to receive(:base_path).and_return('/repo')
          allow(code_manager).to receive(:update)
          allow(code_manager).to receive(:update_submodule)
          allow(CodeManager::Git).to receive(:new).and_return(code_manager)

          allow(task_definition).to receive(:[]).with(:container_definitions).and_return(
            [{
              name: 'web',
              image: 'xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
            }]
          )
          allow(task_definition).to receive(:task_definition_arn).and_return('task_definition_arn')

          allow(task_client).to receive(:register).and_return(task_definition)
          allow(Ecs::Task::Client).to receive(:new).and_return(task_client)

          allow(ecr_client).to receive(:authenticate)
          allow(ecr_client).to receive(:prepare_repository)
          allow(ecr_client).to receive(:push_image)
          allow(Ecr::Client).to receive(:new).and_return(ecr_client)
        end

        shared_examples 'configurable deployment platform' do |deploy_method, config_lookup|
          let(:containers) { [{ name: 'web', build: '.' }, { name: 'app', build: { context: '..' } }] }

          before do
            allow(task_definition).to receive(:[]).with(:container_definitions).and_return(
              [{ name: 'web', image: 'example.com/web:latest' }, { name: 'app', image: 'example.com/app:latest' }]
            )
          end

          { 'linux/amd64' => 'X86_64', 'linux/arm64' => 'ARM64' }.each do |platform, architecture|
            it "uses #{platform} for every build and for the ECS task definition" do
              allow(deploy_config).to receive(config_lookup).and_return(
                path: 'task.yml',
                platform: platform,
                containers: containers,
                task_overrides: { cpu: '512', runtime_platform: { operating_system_family: 'WINDOWS_SERVER_2022_CORE' } }
              )

              client.public_send(deploy_method)

              expect(task_client).to have_received(:register).with(
                'task_definition_path',
                { cpu: '512', runtime_platform: { cpu_architecture: architecture, operating_system_family: 'LINUX' } },
                tag: deploy_job.label
              )
              expect(docker_client).to have_received(:build_image).with(containers[0], 'web', deploy_job.label, platform: platform)
              expect(docker_client).to have_received(:build_image).with(containers[1], 'app', deploy_job.label, platform: platform)
            end
          end

          it 'uses the existing task overrides and the Docker default when platform is omitted' do
            task_overrides = { runtime_platform: { cpu_architecture: 'ARM64', operating_system_family: 'LINUX' } }
            allow(deploy_config).to receive(config_lookup).and_return(
              path: 'task.yml', containers: containers, task_overrides: task_overrides
            )

            client.public_send(deploy_method)

            expect(task_client).to have_received(:register).with('task_definition_path', task_overrides, tag: deploy_job.label)
            expect(docker_client).to have_received(:build_image).with(containers[0], 'web', deploy_job.label)
            expect(docker_client).to have_received(:build_image).with(containers[1], 'app', deploy_job.label)
          end

          [
            { setting: true, standalone: false, supported: true, used: true },
            { setting: nil, standalone: true, supported: true, used: true },
            { setting: nil, standalone: true, supported: false, used: false },
            { setting: nil, standalone: false, supported: true, used: false },
            { setting: false, standalone: true, supported: true, used: false }
          ].each do |params|
            it "#{params[:used] ? 'uses' : 'does not use'} the build cache of each repository when #{params.except(:used)}" do
              allow(Settings).to receive(:dig).and_call_original
              allow(Settings).to receive(:dig).with('docker', 'build', 'cache').and_return(params[:setting])
              allow(Standalone).to receive(:enabled?).and_return(params[:standalone])
              allow(docker_client).to receive(:cache_supported?).and_return(params[:supported])
              allow(ecr_client).to receive(:build_cache) { |repository_name| "#{repository_name}:buildcache" }
              allow(deploy_config).to receive(config_lookup).and_return(path: 'task.yml', containers: containers)

              client.public_send(deploy_method)

              %w[web app].each_with_index do |repository_name, i|
                options = params[:used] ? { cache: "#{repository_name}:buildcache" } : {}
                expect(docker_client).to have_received(:build_image).with(containers[i], repository_name, deploy_job.label, **options)
              end
            end
          end
        end

        describe 'deploy_run_task' do
          let(:run_task_client) { double(Ecs::Deployer::RunTask::Client) }

          it_behaves_like 'configurable deployment platform', :deploy_run_task, :find_run_task do
            before do
              allow(run_task_client).to receive(:execute)
              allow(Ecs::Deployer::RunTask::Client).to receive(:new).and_return(run_task_client)
            end
          end

          it 'should not error' do
            allow(deploy_config).to receive(:find_run_task).and_return(
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ]
            )

            allow(run_task_client).to receive(:execute)
            allow(Ecs::Deployer::RunTask::Client).to receive(:new).and_return(run_task_client)

            expect { client.deploy_run_task }.to_not raise_error
            expect(ecr_client).to have_received(:push_image).with(deploy_job.label, 'xxx', push_latest: true, require_latest: true)
          end

          it 'resolves environment_from_files in container_overrides' do
            allow(File).to receive(:file?).with('/repo/config/app.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/app.env').and_return("DOTENV_KEY=dotenv\nFILE_OVERRIDE=dotenv\nSHARED_KEY=dotenv\n")
            allow(File).to receive(:read).with('/repo/config/shared.yml').and_return(
              {
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => 1,
                'SHARED_KEY' => 'yaml'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_run_task).and_return(
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ],
              container_overrides: [
                {
                  name: 'web',
                  environment_from_files: [
                    './app.env',
                    './shared.yml'
                  ],
                  environment: [
                    { 'INLINE_ONLY' => 'inline' },
                    { 'SHARED_KEY' => 'inline_override' }
                  ]
                }
              ]
            )

            expect(run_task_client).to receive(:execute) do |_task_definition_arn, options|
              expect(
                options[:container_overrides][0][:environment].to_h { |environment| [environment[:name], environment[:value]] }
              ).to eq(
                'DOTENV_KEY' => 'dotenv',
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => '1',
                'INLINE_ONLY' => 'inline',
                'SHARED_KEY' => 'inline_override'
              )
            end
            allow(Ecs::Deployer::RunTask::Client).to receive(:new).and_return(run_task_client)

            expect { client.deploy_run_task }.to_not raise_error
          end

          it 'resolves secrets_from_files in container_overrides' do
            allow(File).to receive(:file?).with('/repo/config/secrets.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared-secrets.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/secrets.env').and_return("DOTENV_SECRET=/dotenv\nFILE_OVERRIDE=/dotenv-override\nSHARED_SECRET=/dotenv-shared\n")
            allow(File).to receive(:read).with('/repo/config/shared-secrets.yml').and_return(
              {
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'SHARED_SECRET' => '/yaml-shared'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_run_task).and_return(
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ],
              container_overrides: [
                {
                  name: 'web',
                  secrets_from_files: [
                    './secrets.env',
                    './shared-secrets.yml'
                  ],
                  secrets: [
                    { 'INLINE_SECRET' => '/inline' },
                    { 'SHARED_SECRET' => '/inline-override' }
                  ]
                }
              ]
            )

            expect(task_client).to receive(:register) do |_task_definition_path, task_overrides, tag:|
              expect(tag).to eq(deploy_job.label)
              expect(
                task_overrides[:container_definitions][0][:secrets].to_h { |secret| [secret[:name], secret[:value_from]] }
              ).to eq(
                'DOTENV_SECRET' => '/dotenv',
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'INLINE_SECRET' => '/inline',
                'SHARED_SECRET' => '/inline-override'
              )
              task_definition
            end
            expect(run_task_client).to receive(:execute) do |_task_definition_arn, options|
              expect(options[:container_overrides]).to eq([])
            end
            allow(Ecs::Deployer::RunTask::Client).to receive(:new).and_return(run_task_client)

            expect { client.deploy_run_task }.to_not raise_error
          end
        end

        describe 'deploy_service' do
          let(:service_client) { double(Ecs::Deployer::Service::Client) }

          it_behaves_like 'configurable deployment platform', :deploy_service, :find_service do
            before do
              allow(Ecs::Deployer::Service::Client).to receive(:new).and_return(service_client)
              allow(service_client).to receive(:exist?).and_return(true)
              allow(service_client).to receive(:update)
            end
          end

          it 'should not error' do
            allow(deploy_config).to receive(:find_service).and_return(
              containers: [
                name: 'web'
              ]
            )
            allow(service_client).to receive(:update)
            allow(service_client).to receive(:exist?).and_return(true)
            allow(Ecs::Deployer::Service::Client).to receive(:new).and_return(service_client)

            expect { client.deploy_service }.to_not raise_error
          end

          context 'when two containers use the same ECR repository' do
            before do
              allow(task_definition).to receive(:[]).with(:container_definitions).and_return(
                [{ name: 'web', image: 'example.com/app:latest' }, { name: 'worker', image: 'example.com/app:latest' }]
              )
              allow(service_client).to receive(:exist?).and_return(true)
              allow(service_client).to receive(:update)
              allow(Ecs::Deployer::Service::Client).to receive(:new).and_return(service_client)
            end

            it 'builds and pushes the image once if the builds are the same' do
              allow(deploy_config).to receive(:find_service).and_return(
                containers: [{ name: 'web', build: { context: '..' } }, { name: 'worker', build: { context: '..' } }]
              )

              client.deploy_service

              expect(docker_client).to have_received(:build_image).once
              expect(ecr_client).to have_received(:push_image).with(deploy_job.label, 'app', push_latest: true, require_latest: true).once
            end

            [
              ['.', { context: './', dockerfile: './Dockerfile', target: nil, args: {} }],
              [{ args: { A: 1, B: 'b' } }, { context: '.', args: { B: 'b', A: '1' }, secret_args: nil }]
            ].each do |first, second|
              it "regards #{first} and #{second} as the same build" do
                allow(deploy_config).to receive(:find_service).and_return(
                  containers: [{ name: 'web', build: first }, { name: 'worker', build: second }]
                )

                client.deploy_service

                expect(ecr_client).to have_received(:push_image).once
              end
            end

            it 'regards builds with different arguments as different' do
              allow(deploy_config).to receive(:find_service).and_return(
                containers: [{ name: 'web', build: { args: { A: 1 } } }, { name: 'worker', build: { args: { A: 2 } } }]
              )

              client.deploy_service

              expect(ecr_client).to have_received(:push_image).twice
            end

            it 'requires latest only if the same repository URI uses it' do
              allow(task_definition).to receive(:[]).with(:container_definitions).and_return(
                [{ name: 'web', image: 'example.com/app:build-1' }, { name: 'log', image: 'other.example.com/app:latest' }, { name: 'proxy', image: 'example.com/team/app' }]
              )
              allow(deploy_config).to receive(:find_service).and_return(containers: [{ name: 'web', build: '.' }])

              client.deploy_service

              expect(ecr_client).to have_received(:push_image).with(deploy_job.label, 'app', push_latest: true, require_latest: false)
            end

            it 'registers the task definition with the image of the job in standalone mode' do
              allow(Standalone).to receive(:enabled?).and_return(true)
              allow(docker_client).to receive(:cache_supported?).and_return(false)
              allow(deploy_config).to receive(:find_service).and_return(containers: [{ name: 'web', build: '.' }])

              client.deploy_service

              expect(task_client).to have_received(:register).with(anything, anything, tag: deploy_job.label, build_container_names: ['web'])
            end

            it 'builds and pushes every image if the builds are different' do
              allow(deploy_config).to receive(:find_service).and_return(
                containers: [{ name: 'web', build: '.' }, { name: 'worker', build: { context: '..' } }]
              )

              client.deploy_service

              expect(docker_client).to have_received(:build_image).twice
              expect(ecr_client).to have_received(:push_image).twice
            end
          end

          it 'resolves environment_from_files in container_overrides and applies them to task_overrides' do
            allow(File).to receive(:file?).with('/repo/config/app.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/app.env').and_return("DOTENV_KEY=dotenv\nFILE_OVERRIDE=dotenv\nSHARED_KEY=dotenv\n")
            allow(File).to receive(:read).with('/repo/config/shared.yml').and_return(
              {
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => 1,
                'SHARED_KEY' => 'yaml'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_service).and_return(
              path: 'service.yml',
              containers: [
                name: 'web'
              ],
              task_overrides: {
                container_definitions: [
                  {
                    name: 'web',
                    environment: [
                      { name: 'EXISTING_ONLY', value: 'existing' },
                      { name: 'SHARED_KEY', value: 'task_override' }
                    ]
                  }
                ]
              },
              container_overrides: [
                {
                  name: 'web',
                  command: %w[bundle exec puma],
                  environment_from_files: [
                    './app.env',
                    './shared.yml'
                  ],
                  environment: [
                    { 'INLINE_ONLY' => 'inline' },
                    { 'SHARED_KEY' => 'inline_override' }
                  ]
                }
              ]
            )

            expect(task_client).to receive(:register) do |_task_definition_path, task_overrides, tag:|
              expect(tag).to eq(deploy_job.label)
              expect(task_overrides[:container_definitions][0][:command]).to eq(%w[bundle exec puma])
              expect(
                task_overrides[:container_definitions][0][:environment].to_h { |environment| [environment[:name], environment[:value]] }
              ).to eq(
                'EXISTING_ONLY' => 'existing',
                'DOTENV_KEY' => 'dotenv',
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => '1',
                'INLINE_ONLY' => 'inline',
                'SHARED_KEY' => 'inline_override'
              )
              task_definition
            end
            allow(service_client).to receive(:update)
            allow(service_client).to receive(:exist?).and_return(true)
            allow(Ecs::Deployer::Service::Client).to receive(:new).and_return(service_client)

            expect { client.deploy_service }.to_not raise_error
          end

          it 'resolves secrets_from_files in container_overrides and applies them to task_overrides' do
            allow(File).to receive(:file?).with('/repo/config/secrets.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared-secrets.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/secrets.env').and_return("DOTENV_SECRET=/dotenv\nFILE_OVERRIDE=/dotenv-override\nSHARED_SECRET=/dotenv-shared\n")
            allow(File).to receive(:read).with('/repo/config/shared-secrets.yml').and_return(
              {
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'SHARED_SECRET' => '/yaml-shared'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_service).and_return(
              path: 'service.yml',
              containers: [
                name: 'web'
              ],
              task_overrides: {
                container_definitions: [
                  {
                    name: 'web',
                    secrets: [
                      { name: 'EXISTING_SECRET', value_from: '/existing' },
                      { name: 'SHARED_SECRET', value_from: '/task-override' }
                    ]
                  }
                ]
              },
              container_overrides: [
                {
                  name: 'web',
                  secrets_from_files: [
                    './secrets.env',
                    './shared-secrets.yml'
                  ],
                  secrets: [
                    { 'INLINE_SECRET' => '/inline' },
                    { 'SHARED_SECRET' => '/inline-override' }
                  ]
                }
              ]
            )

            expect(task_client).to receive(:register) do |_task_definition_path, task_overrides, tag:|
              expect(tag).to eq(deploy_job.label)
              expect(
                task_overrides[:container_definitions][0][:secrets].to_h { |secret| [secret[:name], secret[:value_from]] }
              ).to eq(
                'EXISTING_SECRET' => '/existing',
                'DOTENV_SECRET' => '/dotenv',
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'INLINE_SECRET' => '/inline',
                'SHARED_SECRET' => '/inline-override'
              )
              task_definition
            end
            allow(service_client).to receive(:update)
            allow(service_client).to receive(:exist?).and_return(true)
            allow(Ecs::Deployer::Service::Client).to receive(:new).and_return(service_client)

            expect { client.deploy_service }.to_not raise_error
          end
        end

        describe 'deploy_scheduled_task' do
          let(:scheduled_task_client) { double(Ecs::Deployer::ScheduledTask::Client) }

          it_behaves_like 'configurable deployment platform', :deploy_scheduled_task, :find_scheduled_task_target do
            before do
              allow(deploy_config).to receive(:find_scheduled_task_rule).and_return(rule: 'nightly', expression: 'cron(0 0 * * ? *)')
              allow(Ecs::Deployer::ScheduledTask::Target).to receive(:build).and_return(ecs_parameters: { task_definition_arn: 'task_definition_arn' })
              allow(Ecs::Deployer::ScheduledTask::Client).to receive(:new).and_return(scheduled_task_client)
              allow(scheduled_task_client).to receive(:update)
            end
          end

          it 'resolves environment_from_files in container_overrides' do
            allow(File).to receive(:file?).with('/repo/config/app.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/app.env').and_return("DOTENV_KEY=dotenv\nFILE_OVERRIDE=dotenv\nSHARED_KEY=dotenv\n")
            allow(File).to receive(:read).with('/repo/config/shared.yml').and_return(
              {
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => 1,
                'SHARED_KEY' => 'yaml'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_scheduled_task_rule).and_return(
              rule: 'nightly',
              expression: 'cron(0 0 * * ? *)',
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ]
            )
            allow(deploy_config).to receive(:find_scheduled_task_target).and_return(
              name: 'job',
              path: 'task.yml',
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ],
              container_overrides: [
                {
                  name: 'web',
                  environment_from_files: [
                    './app.env',
                    './shared.yml'
                  ],
                  environment: [
                    { 'INLINE_ONLY' => 'inline' },
                    { 'SHARED_KEY' => 'inline_override' }
                  ]
                }
              ]
            )

            expect(Ecs::Deployer::ScheduledTask::Target).to receive(:build) do |_deploy_job, _task_definition_arn, target_config, _logger|
              expect(
                target_config[:container_overrides][0][:environment].to_h { |environment| [environment[:name], environment[:value]] }
              ).to eq(
                'DOTENV_KEY' => 'dotenv',
                'FILE_OVERRIDE' => 'yaml',
                'YAML_KEY' => '1',
                'INLINE_ONLY' => 'inline',
                'SHARED_KEY' => 'inline_override'
              )
              { ecs_parameters: { task_definition_arn: 'task_definition_arn' } }
            end
            allow(scheduled_task_client).to receive(:update)
            allow(Ecs::Deployer::ScheduledTask::Client).to receive(:new).and_return(scheduled_task_client)

            expect { client.deploy_scheduled_task }.to_not raise_error
          end

          it 'resolves secrets_from_files in container_overrides' do
            allow(File).to receive(:file?).with('/repo/config/secrets.env').and_return(true)
            allow(File).to receive(:file?).with('/repo/config/shared-secrets.yml').and_return(true)
            allow(File).to receive(:read).with('/repo/config/secrets.env').and_return("DOTENV_SECRET=/dotenv\nFILE_OVERRIDE=/dotenv-override\nSHARED_SECRET=/dotenv-shared\n")
            allow(File).to receive(:read).with('/repo/config/shared-secrets.yml').and_return(
              {
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'SHARED_SECRET' => '/yaml-shared'
              }.to_yaml
            )

            allow(deploy_config).to receive(:find_scheduled_task_rule).and_return(
              rule: 'nightly',
              expression: 'cron(0 0 * * ? *)',
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ]
            )
            allow(deploy_config).to receive(:find_scheduled_task_target).and_return(
              name: 'job',
              path: 'task.yml',
              containers: [
                name: 'web',
                image: ' xxx.dkr.ecr.ap-northeast-1.amazonaws.com/xxx:latest'
              ],
              container_overrides: [
                {
                  name: 'web',
                  secrets_from_files: [
                    './secrets.env',
                    './shared-secrets.yml'
                  ],
                  secrets: [
                    { 'INLINE_SECRET' => '/inline' },
                    { 'SHARED_SECRET' => '/inline-override' }
                  ]
                }
              ]
            )

            expect(task_client).to receive(:register) do |_task_definition_path, task_overrides, tag:|
              expect(tag).to eq(deploy_job.label)
              expect(
                task_overrides[:container_definitions][0][:secrets].to_h { |secret| [secret[:name], secret[:value_from]] }
              ).to eq(
                'DOTENV_SECRET' => '/dotenv',
                'FILE_OVERRIDE' => '/yaml-override',
                'YAML_SECRET' => '/yaml',
                'INLINE_SECRET' => '/inline',
                'SHARED_SECRET' => '/inline-override'
              )
              task_definition
            end
            expect(Ecs::Deployer::ScheduledTask::Target).to receive(:build) do |_deploy_job, _task_definition_arn, target_config, _logger|
              expect(target_config[:container_overrides][0]).to eq(
                name: 'web',
                secrets: [
                  { name: 'DOTENV_SECRET', value_from: '/dotenv' },
                  { name: 'FILE_OVERRIDE', value_from: '/yaml-override' },
                  { name: 'YAML_SECRET', value_from: '/yaml' },
                  { name: 'INLINE_SECRET', value_from: '/inline' },
                  { name: 'SHARED_SECRET', value_from: '/inline-override' }
                ]
              )
              { ecs_parameters: { task_definition_arn: 'task_definition_arn' } }
            end
            allow(scheduled_task_client).to receive(:update)
            allow(Ecs::Deployer::ScheduledTask::Client).to receive(:new).and_return(scheduled_task_client)

            expect { client.deploy_scheduled_task }.to_not raise_error
          end
        end
      end
    end
  end
end
