module Genova
  module Deploy
    module Step
      class StdoutHook
        def initialize
          @logger = ::Logger.new($stdout)
        end

        def start_step(params)
          @logger.info("Deploy step ##{params[:index]}.")
        end

        def start_deploy(_params); end

        def complete_deploy(_params); end

        def complete_steps(params)
          message = if params[:skip_deploy]
                      'All builds and ECR pushes are complete. No deployment was performed.'
                    elsif params[:pending]
                      'All steps have been executed. Some service updates are still in progress.'
                    else
                      'All deployments are complete.'
                    end
          @logger.info(message)
        end
      end
    end
  end
end
