require 'rails_helper'
require 'thor'
require_relative '../../../lib/tasks/deploy'

RSpec.describe GenovaCli::Deploy do
  before do
    allow_any_instance_of(described_class).to receive(:linux_user_name).and_return('alice')
    allow(Genova::Deploy::Runner).to receive(:new).and_return(double(run: nil))
    allow(DeployJob).to receive(:generate_id).and_return(SecureRandom.uuid)
  end

  {
    'service' => ['--service', 'service'],
    'run-task' => ['--run_task', 'task'],
    'scheduled-task' => ['--scheduled_task_rule', 'rule', '--scheduled_task_target', 'target']
  }.each do |command, arguments|
    it "records the login user for #{command}" do
      described_class.start([command, '--repository', 'repository', *arguments])

      job = DeployJob.find(DeployJob.generate_id)
      expect(job.linux_user_name).to eq('alice')
      expect(job.slack_user_name).to be_nil
      expect(job.skip_deploy?).to be(false)
    end

    it "records that deployment is skipped for #{command}" do
      described_class.start([command, '--repository', 'repository', *arguments, '--skip-deploy'])

      expect(DeployJob.find(DeployJob.generate_id).skip_deploy?).to be(true)
    end
  end

  it 'passes the login user to the workflow runner' do
    expect(Genova::Deploy::Workflow::Runner).to receive(:call).with(
      'workflow', instance_of(Genova::Deploy::Step::StdoutHook),
      hash_including(linux_user_name: 'alice', mode: DeployJob.mode.find_value(:manual))
    )

    described_class.start(['workflow', '--name', 'workflow'])
  end

  it 'passes skip-deploy and no-cache options to the workflow runner' do
    expect(Genova::Deploy::Workflow::Runner).to receive(:call).with(
      'workflow', instance_of(Genova::Deploy::Step::StdoutHook),
      hash_including(skip_deploy: true, no_cache: true)
    )

    described_class.start(['workflow', '--name', 'workflow', '--skip-deploy', '--no-cache'])
  end

  it 'passes the branch option to the workflow runner' do
    expect(Genova::Deploy::Workflow::Runner).to receive(:call).with(
      'workflow', instance_of(Genova::Deploy::Step::StdoutHook),
      hash_including(branch: 'feature/foo')
    )

    described_class.start(['workflow', '--name', 'workflow', '--branch', 'feature/foo'])
  end

  it 'passes the tag option to the workflow runner' do
    expect(Genova::Deploy::Workflow::Runner).to receive(:call).with(
      'workflow', instance_of(Genova::Deploy::Step::StdoutHook), hash_including(tag: 'v1')
    )

    described_class.start(['workflow', '--name', 'workflow', '--tag', 'v1'])
  end

  it 'does not run the workflow if it is not confirmed' do
    allow(HighLine).to receive(:new).and_return(instance_double(HighLine, agree: false))
    expect(Genova::Deploy::Workflow::Runner).not_to receive(:call)

    described_class.start(['workflow', '--name', 'workflow', '--interactive'])
  end

  %w[--override-container --override-command].each do |option|
    it "rejects #{option} with --skip-deploy before creating a job" do
      expect(DeployJob).not_to receive(:new)

      expect do
        described_class.start(['run-task', '-r', 'repository', '--run-task', 'task', '--skip-deploy', option, 'value'])
      end.to raise_error(Genova::Exceptions::InvalidArgumentError, /cannot be combined/)
    end
  end

  it 'exits with a failure status when the arguments are invalid' do
    expect { described_class.start(['service', '--bogus']) }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      .and output(/No value provided for required options/).to_stderr
  end
end
