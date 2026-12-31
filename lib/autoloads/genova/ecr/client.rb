module Genova
  module Ecr
    class Client
      IMAGE_TAG_LATEST = 'latest'.freeze
      IMAGE_TAG_BUILD_CACHE = 'buildcache'.freeze

      def initialize(logger)
        @ecr = Aws::ECR::Client.new
        @logger = logger
        @base_path = base_path

        ::Docker.options[:read_timeout] = Settings.ecr.read_timeout
      end

      def authenticate
        authorization_token = @ecr.get_authorization_token[:authorization_data][0][:authorization_token]
        username, password = Base64.strict_decode64(authorization_token).split(':')
        ::Docker.authenticate!(username:, password:, serveraddress: "https://#{@base_path}")
        login(username, password)
      end

      def build_cache(repository_name)
        "#{@base_path}/#{repository_name}:#{IMAGE_TAG_BUILD_CACHE}"
      end

      def prepare_repository(repository_name)
        next_token = nil
        has_repository = false

        loop do
          results = @ecr.describe_repositories(next_token:)
          next_token = results[:next_token]

          if results[:repositories].find { |item| item[:repository_name] == repository_name }.present?
            has_repository = true
            break
          end

          break if next_token.nil?
        end

        unless has_repository
          raise Exceptions::ValidationError, "Repository does not exist. [#{repository_name}]" unless Settings.ecr.create_repository

          @ecr.create_repository(repository_name:)
        end
      end

      def push_image(image_tag, repository_name, push_latest: true, require_latest: false)
        repository = "#{@base_path}/#{repository_name}"
        tags = push_latest ? [IMAGE_TAG_LATEST, image_tag] : [image_tag]
        # `latest` may already refer to the image of another deployment on the same Docker daemon.
        image = ::Docker::Image.get("#{repository_name}:#{image_tag}")
        tags.each { |tag| image.tag(repo: repository, tag:) }

        tags.each do |tag|
          push(image, "#{repository}:#{tag}")
        rescue Exceptions::ImagePushError => e
          # `latest` is always rejected if tags are immutable.
          raise e if tag != IMAGE_TAG_LATEST || require_latest

          @logger.warn(e.message)
        end
      end

      private

      # `docker build` does not use the credentials of the Docker API, which are needed for private base images.
      def login(username, password)
        login_command = ['docker', 'login', @base_path, '-u', username, '--password-stdin']
        filtered_command = %(docker login #{@base_path} -u {FILTERED} --password-stdin)
        exit_code = Genova::Command::Executor.call(login_command, @logger, filtered_command:, stdin_data: password)

        @logger.warn('Private base images in the ECR cannot be pulled because `docker login` failed.') unless exit_code.zero?
      end

      # Docker responds with 200 even if the push fails, and reports the error in the response body.
      def push(image, repo_tag)
        body = +''
        image.push(nil, repo_tag:) { |chunk| body << chunk }

        error = body.each_line.filter_map { |line| JSON.parse(line)['error'] if line.present? }.first
        raise Exceptions::ImagePushError, "Failed to push the image to the ECR. [#{repo_tag}] #{error}" if error

        @logger.info("Push the built image to the ECR. [#{repo_tag}]")
      end

      def base_path
        account = ENV.fetch('AWS_ACCOUNT_ID', '')
        account = Aws::STS::Client.new.get_caller_identity[:account] if account.blank?

        "#{account}.dkr.ecr.#{ENV.fetch('AWS_REGION')}.amazonaws.com"
      end
    end
  end
end
