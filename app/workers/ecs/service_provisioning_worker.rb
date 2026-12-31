module Ecs
  class ServiceProvisioningWorker
    LOG_SEPARATOR = '-' * 96
    # Tasks stopped by a normal scale-in, unlike tasks that failed health checks.
    SCALE_IN_REASON = 'Scaling activity initiated by'.freeze
    # DescribeTasks accepts up to 100 tasks.
    MAX_DESCRIBE_TASKS = 100
    # The logs of a job are stored in a single MongoDB document, which is limited to 16 MB.
    MAX_STATUS_LOGS = 200

    include Sidekiq::Worker
    include Genova::Sidekiq::SlackAlert

    sidekiq_options queue: :ecs_service_provisioning, retry: false

    def perform(id)
      deploy_job = DeployJob.find(id)
      monitor(deploy_job)
    rescue => e
      raise e if deploy_job.nil?

      logger = Genova::Logger::MongodbLogger.new(deploy_job)
      logger.error('Deployment failed.')
      logger.error(e.message)
      logger.error(e.backtrace.join("\n"))

      deploy_job.update_status_failure
      return if deploy_job.slack_timestamp.blank?

      # Slack identifies a thread by a string with six decimal places, but the field is a Float.
      send_error(e, format('%.6f', deploy_job.slack_timestamp), deploy_job.slack_user_id)
    end

    def monitor(deploy_job)
      @deploy_job = deploy_job
      @ecs_client = Aws::ECS::Client.new

      @logger = Genova::Logger::MongodbLogger.new(@deploy_job)
      @logger.info('Start monitoring.')
      @logger.info(LOG_SEPARATOR)

      wait_for_task_replacement
      @deploy_job.finished
    end

    private

    def wait_for_task_replacement
      wait_time = 0

      loop do
        sleep(Settings.ecs.polling_interval)
        wait_time += Settings.ecs.polling_interval

        # Auto scaling may change the count during the update.
        desired_count = @ecs_client.describe_services(
          cluster: @deploy_job.cluster,
          services: [@deploy_job.service]
        )[:services][0][:desired_count]
        response = retrieve_status(@deploy_job.task_definition_arn)

        @logger.info("Service is being updated... [#{response[:new_registerd_task_count]}/#{desired_count}] (#{wait_time}s elapsed)")
        @logger.info("New task: #{@deploy_job.task_definition_arn}")

        if response[:status_logs].count.positive?
          response[:status_logs].each do |log|
            @logger.info(log)
          end

          @logger.info(LOG_SEPARATOR)
        end

        if response[:new_registerd_task_count] == desired_count && response[:current_task_count].zero?
          @logger.info("All tasks have been replaced. [#{response[:new_registerd_task_count]}/#{desired_count}]")
          @logger.info("New task definition [#{@deploy_job.task_definition_arn}]")

          @deploy_job.update_status_complate(task_arns: response[:task_arns])
          break

        elsif wait_time > Settings.ecs.wait_timeout
          @logger.info("New task definition [#{@deploy_job.task_definition_arn}]")
          raise Genova::Exceptions::DeployTimeoutError, 'Monitoring service changes, timeout reached.'
        end
      end
    end

    def detect_stopped_task(task_definition_arn)
      stopped_tasks = @ecs_client.list_tasks(
        cluster: @deploy_job.cluster,
        service_name: @deploy_job.service,
        desired_status: 'STOPPED'
      ).flat_map { |page| page[:task_arns] }

      describe_tasks(stopped_tasks).each do |task|
        next if task[:task_definition_arn] != task_definition_arn || task[:stopped_reason].to_s.start_with?(SCALE_IN_REASON)

        raise Genova::Exceptions::TaskStoppedError, task[:stopped_reason]
      end
    end

    def retrieve_status(task_definition_arn)
      detect_stopped_task(task_definition_arn)

      # Get current tasks.
      task_arns = @ecs_client.list_tasks(
        cluster: @deploy_job.cluster,
        service_name: @deploy_job.service,
        desired_status: 'RUNNING'
      ).flat_map { |page| page[:task_arns] }

      new_registerd_task_count = 0
      current_task_count = 0
      status_logs = []

      if task_arns.size.positive?
        status_logs << 'Current services:'

        describe_tasks(task_arns).each do |task|
          if task_definition_arn == task[:task_definition_arn]
            new_registerd_task_count += 1 if task[:last_status] == 'RUNNING'
          else
            current_task_count += 1
          end

          next if status_logs.size > MAX_STATUS_LOGS

          status_logs << "- Task ARN: #{task[:task_arn]}"
          status_logs << "  Task definition ARN: #{task[:task_definition_arn]} [#{task[:last_status]}]"
        end
      else
        status_logs << 'All old tasks have been stopped. Wait for a new task to start.'
      end

      {
        current_task_count:,
        new_registerd_task_count:,
        status_logs:,
        task_arns:
      }
    end

    def describe_tasks(task_arns)
      task_arns.each_slice(MAX_DESCRIBE_TASKS).flat_map do |arns|
        @ecs_client.describe_tasks(cluster: @deploy_job.cluster, tasks: arns)[:tasks]
      end
    end
  end
end
