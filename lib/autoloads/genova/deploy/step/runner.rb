module Genova
  module Deploy
    module Step
      class Runner
        class << self
          def call(steps, callback, options)
            settings = find_all_repository_settings(steps, options)
            deploying_ids = []

            steps.each.with_index(1) do |step, i|
              callback.start_step(index: i)

              repository_name = options[:repository] || step[:repository]
              repository_settings = settings[i - 1]

              step[:resources].each do |resource|
                service, run_task, scheduled_task = extract_resources(step[:type], resource)
                scheduled_task_rule, scheduled_task_target = extract_scheduled_task(scheduled_task) if scheduled_task.present?

                deploy_job = DeployJob.create!(
                  id: DeployJob.generate_id,
                  type: DeployJob.type.find_value(step[:type]),
                  status: DeployJob.status.find_value(:initial),
                  mode: options[:mode],
                  slack_user_id: options[:slack_user_id],
                  slack_user_name: options[:slack_user_name],
                  linux_user_name: options[:linux_user_name],
                  skip_deploy: options[:skip_deploy] == true,
                  slack_timestamp: options[:slack_timestamp],
                  account: Settings.github.account,
                  repository: repository_settings.present? ? repository_settings[:name] : repository_name,
                  alias: repository_settings.present? ? repository_settings[:alias] : nil,
                  branch: find_branch(step, i, options),
                  tag: options[:branch].present? ? nil : options[:tag],
                  cluster: step[:cluster],
                  service:,
                  scheduled_task_rule:,
                  scheduled_task_target:,
                  run_task:,
                  note: options[:note]
                )

                callback.start_deploy(deploy_job:)

                if options[:slack_timestamp].present?
                  bot = Slack::Interactive::Bot.new(parent_message_ts: options[:slack_timestamp])
                  canceller = bot.show_stop_button(deploy_job.id).ts
                end

                begin
                  Deploy::Runner.new(deploy_job, force: options[:force], async_wait: step[:async_wait], no_cache: options[:no_cache]).run
                ensure
                  bot.delete_stop_button(canceller, deploy_job) if bot
                end

                callback.complete_deploy(deploy_job:)
                deploying_ids << deploy_job.id if deploy_job.status == DeployJob.status.find_value(:deploying)
              end
            end

            # Asynchronous updates may have finished while the later steps were running.
            pending = deploying_ids.any? && DeployJob.where(:id.in => deploying_ids, status: DeployJob.status.find_value(:deploying)).exists?
            callback.complete_steps(user: options[:slack_user_id], skip_deploy: options[:skip_deploy], pending:)
          end

          # Resolved up front so that a step defined with an unusable `alias` is rejected before
          # any earlier step is deployed, instead of leaving the workflow half applied.
          def find_all_repository_settings(steps, options)
            steps.map { |step| find_repository_settings(step, options) }
          end

          # `options[:repository]` is supplied by auto deploy and keeps taking precedence, so a step
          # written in `deploy.yml` cannot redirect the deployment to another entry.
          def find_repository_settings(step, options)
            return Genova::Config::SettingsHelper.find_repository(options[:repository]) if options[:repository].present?

            Genova::Config::SettingsHelper.find_step_repository(step)
          end

          # Priority is `options[:branch]` and `options[:tag]` (whole workflow), `options[:branches]`
          # (per step), then the branch defined in `settings.yml`.
          def find_branch(step, index, options)
            return options[:branch] if options[:branch].present?
            return if options[:tag].present?

            override = (options[:branches] || []).find { |k| k[:step] == index }
            override.present? && override[:branch].present? ? override[:branch] : step[:branch]&.to_s
          end

          def extract_resources(type, resource)
            results = [
              type == DeployJob.type.find_value(:service).to_s ? resource : nil,
              type == DeployJob.type.find_value(:run_task).to_s ? resource : nil,
              type == DeployJob.type.find_value(:scheduled_task).to_s ? resource : nil
            ]
            raise Exceptions::ValidationError, 'Type must be one of `service`, `run_task`, or `scheduled_task`.' if results.all?(&:nil?)

            results
          end

          def extract_scheduled_task(scheduled_task)
            parts = scheduled_task.split(':')
            raise Exceptions::ValidationError, 'For scheduled task, specify the resource name separated by a colon between the rule and target.' unless parts.size == 2

            parts
          end
        end
      end
    end
  end
end
