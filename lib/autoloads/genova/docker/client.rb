module Genova
  module Docker
    class Client
      BUILD_KEY = 'com.metaps.genova.build_key'.freeze

      attr_accessor :no_cache

      def initialize(code_manager, logger)
        @code_manager = code_manager
        @logger = logger
        @cipher = Genova::Utils::Cipher.new(logger)
      end

      def build_image(container_config, repository_name, tag, platform: nil)
        @logger.info('Building image...')
        build = parse_docker_build(container_config[:build])

        config_base_path = Pathname(@code_manager.base_path).join('config').to_s
        docker_base_path = File.expand_path(build[:context], config_base_path)
        docker_file_path = Pathname(docker_base_path).join(build[:docker_filename]).to_s

        raise Exceptions::ValidationError, "#{build[:docker_filename]} does not exist. [#{docker_file_path}]" unless File.file?(docker_file_path)

        validate_path!(docker_base_path)
        validate_path!(docker_file_path)

        @logger.info("Detect docker build path [#{docker_base_path}]")

        base_command = build_base_command(repository_name, tag, docker_file_path, platform:)

        command = [*base_command, *build[:options], docker_base_path]
        filtered_command = [*base_command, *build[:filtered_options], docker_base_path].join(' ')

        start_time = Time.now
        exit_code = Genova::Command::Executor.call(command, @logger, filtered_command:)

        raise Exceptions::ImageBuildError, "Image #{repository_name} build failed. Please check build log for details." unless exit_code.zero?

        end_time = Time.now
        build_time = (end_time - start_time).round(2)

        @logger.info("Docker build time: #{build_time} seconds.")

        build_time
      end

      private

      # Prevents a repository from sending files of genova to the build.
      def validate_path!(path)
        root = File.realpath(@code_manager.repos_path)
        real_path = File.realpath(path)
        return if real_path == root || real_path.start_with?("#{root}/")

        raise Exceptions::ValidationError, "Path is outside the repository. [#{path}]"
      end

      # The values come from the repository to be deployed, so the command must not be passed to a shell.
      def build_base_command(repository_name, tag, docker_file_path, platform:)
        command = [
          'docker', 'build',
          '-t', "#{repository_name}:latest",
          '-t', "#{repository_name}:#{tag}",
          '-f', docker_file_path,
          '--label', "#{BUILD_KEY}=#{SecureRandom.alphanumeric(8)}"
        ]
        command.push('-m', Settings.docker.build.memory.to_s) if Settings.dig('docker', 'build', 'memory').present?
        command.push('--no-cache') if @no_cache
        command.push('--platform', platform) if platform

        command
      end

      def parse_build_string(context)
        {
          options: [],
          filtered_options: [],
          context: context || '.',
          docker_filename: 'Dockerfile'
        }
      end

      def parse_build_hash(build)
        options = []
        filtered_options = []

        if build[:target].present?
          options.push('--target', build[:target].to_s)
          filtered_options.push('--target', build[:target].to_s)
        end

        if build[:args].is_a?(Hash)
          build[:args].each do |key, value|
            encrypted = @cipher.encrypt_format?(value)

            options.push('--build-arg', "#{key}=#{encrypted ? @cipher.decrypt(value) : value}")
            filtered_options.push('--build-arg', "#{key}=#{encrypted ? '{FILTERED}' : value}")
          end
        end

        if build[:secret_args].is_a?(Hash)
          build[:secret_args].each do |key, value|
            options.push('--build-arg', "#{key}=#{Genova::Utils::SecretFetcher.call(value)}")
            filtered_options.push('--build-arg', "#{key}={FILTERED}")
          end
        end

        {
          options:,
          filtered_options:,
          context: build[:context] || '.',
          docker_filename: build[:dockerfile] || 'Dockerfile'
        }
      end

      def parse_docker_build(build)
        if build.is_a?(String)
          parse_build_string(build)
        else
          parse_build_hash(build)
        end
      end
    end
  end
end
