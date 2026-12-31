class DeployJob
  include Mongoid::Document
  include Mongoid::Timestamps
  include Genova::Standalone::MemoryPersistence

  extend Enumerize

  NOTE_MAX_LENGTH = 1000

  enumerize :type, in: %i[run_task service scheduled_task]
  enumerize :status, in: %i[initial provisioning deploying success failure reserved_cancel cancel]
  enumerize :mode, in: %i[manual auto slack]

  field :id, type: String
  field :type, type: String
  field :skip_deploy, type: Boolean, default: false
  field :status, type: String
  field :mode, type: String
  field :slack_user_id, type: String
  field :slack_user_name, type: String
  field :linux_user_name, type: String
  field :slack_timestamp, type: Float
  field :repository, type: String
  field :account, type: String
  field :branch, type: String
  field :tag, type: String
  field :alias, type: String
  field :commit_id, type: String
  field :cluster, type: String
  field :run_task, type: String
  field :override_container, type: String
  field :override_command, type: String
  field :service, type: String
  field :scheduled_task_rule, type: String
  field :scheduled_task_target, type: String
  field :logs, type: Array
  field :task_definition_arn, type: String
  field :task_arns, type: Array
  field :started_at, type: Time
  field :finished_at, type: Time
  field :docker_build_time, type: Float
  field :execution_time, type: Float
  field :deployment_tag, type: String
  field :note, type: String

  validates :mode, :account, :repository, :cluster, presence: true
  validates :note, length: { maximum: NOTE_MAX_LENGTH }, allow_blank: true
  validate :note_must_be_present, if: :note_required?, on: :create
  validate :check_type

  before_validation :truncate_note

  def self.generate_id
    id = Time.now.utc.strftime('%Y%m%d-%H%M%S')
    # Parallel jobs on separate runners have no shared index that rejects a duplicate ID.
    Genova::Standalone.enabled? ? "#{id}-#{SecureRandom.hex(4)}" : id
  end

  def self.note_required?
    Settings.deploy.note_required == true
  end

  def label
    "build-#{id}"
  end

  def executor_name
    name = mode == self.class.mode.find_value(:slack) ? slack_user_name : linux_user_name
    name.presence || 'unknown'
  end

  def self.latest_deployments
    pipeline = [
      { '$sort' => { 'created_at': -1 } },
      { '$match' => { '$or': [
        { 'type': DeployJob.type.find_value(:service) },
        { 'type': DeployJob.type.find_value(:scheduled_task) }
      ] } },
      { '$match' => { 'status': 'success' } },
      { '$match' => { 'skip_deploy': { '$ne': true } } },
      { '$group' => {
        '_id' => {
          'cluster': '$cluster',
          'type': '$type',
          'service': '$service',
          'scheduled_task_rule': '$scheduled_task_rule',
          'scheduled_task_target': '$scheduled_task_target'
        },
        'id': { '$first' => '$_id' },
        'cluster': { '$first' => '$cluster' },
        'type': { '$first' => '$type' },
        'service': { '$first' => '$service' },
        'scheduled_task_rule': { '$first' => '$scheduled_task_rule' },
        'scheduled_task_target': { '$first' => '$scheduled_task_target' },
        'repository': { '$first' => '$repository' },
        'branch': { '$first' => '$branch' },
        'tag': { '$first' => '$tag' },
        'created_at': { '$first' => '$created_at' }
      } },
      { '$project' => { '_id': 0 } },
      { '$sort' => {
        'cluster' => 1,
        'type' => -1,
        'service' => 1,
        'scheduled_task_rule' => 1,
        'scheduled_task_target' => 1
      } }
    ]

    deploy_job = DeployJob.collection.aggregate(pipeline)

    results = {}
    deploy_job.each do |value|
      results[value[:cluster]] = [] if results[value[:cluster]].nil?
      results[value[:cluster]] << {
        id: value[:id],
        type: value[:type],
        service: value[:service],
        scheduled_task_rule: value[:scheduled_task_rule],
        scheduled_task_target: value[:scheduled_task_target],
        repository: value[:repository],
        branch: value[:branch],
        tag: value[:tag],
        created_at: value[:created_at].in_time_zone
      }
    end

    results
  end

  def self.delete_invalid_jobs
    one_day_ago = Time.now - 1.day
    deleted_count = DeployJob.where(:created_at.lt => one_day_ago, :status.in => %i[initial provisioning deploying]).delete_all

    logger.info("Deleted #{deleted_count} invalid jobs.")
  end

  def update_status_provisioning(commit_id)
    self.status = DeployJob.status.find_value(:provisioning).to_s
    self.started_at = Time.now.utc
    self.commit_id = commit_id
    save

    logger.info('Deploy status updated. [provisioning]')
  end

  def update_status_deploying
    self.status = DeployJob.status.find_value(:deploying).to_s
    save

    logger.info('Deploy status updated. [deploying]')
  end

  def update_status_complate(params = {})
    self.status = DeployJob.status.find_value(:success).to_s
    self.finished_at = Time.now.utc
    self.execution_time = finished_at.to_f - started_at.to_f
    self.task_arns = params[:task_arns] if params[:task_arns].present?
    self.task_definition_arn = params[:task_definition_arn] if params[:task_definition_arn].present?
    save

    logger.info('Deploy status updated. [complete]')
  end

  def update_status_failure
    self.status = DeployJob.status.find_value(:failure).to_s
    self.finished_at = Time.now.utc
    self.execution_time = finished_at.to_f - started_at.to_f if started_at.present?
    save

    logger.info('Deploy status updated. [failure]')
  end

  def update_status_reserved_cancel
    self.status = DeployJob.status.find_value(:reserved_cancel).to_s
    save

    logger.info('Deploy status updated. [reserved cancel]')
  end

  def update_status_cancel
    self.status = DeployJob.status.find_value(:cancel).to_s
    self.finished_at = Time.now.utc
    self.execution_time = finished_at.to_f - started_at.to_f
    save

    logger.info('Deploy status updated. [cancel]')
  end

  def finished
    return if skip_deploy?
    return unless Settings.github.deployment_tag && branch.present?

    logger.info("Push tags to Git. [#{label}]")

    code_manager = Genova::CodeManager::Git.new(
      repository,
      branch:,
      tag:,
      alias: self.alias,
      logger:
    )
    code_manager.release(label, commit_id)

    self.deployment_tag = label
    save

    logger.info('Deployment is complete.')
  rescue ::Git::Error => e
    # ECS has already been updated, so the deployment is not treated as a failure.
    logger.error("Failed to push the deployment tag. [#{label}] #{e.message}")
  end

  private

  def logger
    Genova::Logger::MongodbLogger.new(self)
  end

  def check_type
    errors[:base] << 'Please specify deploy type.' unless type.present?
  end

  def note_required?
    self.class.note_required? && mode != DeployJob.mode.find_value(:auto)
  end

  def note_must_be_present
    errors.add(:note, :blank) if note.blank?
  end

  def truncate_note
    self.note = note.to_s.truncate(NOTE_MAX_LENGTH, omission: '') if note.present?
  end
end
