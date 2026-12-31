module Genova
  module Docker
    class Client
      BUILD_KEY = 'com.metaps.genova.build_key'.freeze
      CONTAINERD_DRIVER_TYPE = 'io.containerd.snapshotter.v1'.freeze

      attr_accessor :no_cache

      def initialize(code_manager, logger)
        @code_manager = code_manager
        @logger = logger
        @cipher = Genova::Utils::Cipher.new(logger)
      end

      def build_image(container_config, repository_name, tag, platform: nil, cache: nil)
        @logger.info('Building image...')
        build = parse_docker_build(container_config[:build])

        config_base_path = Pathname(@code_manager.base_path).join('config').to_s
        docker_base_path = File.expand_path(build[:context], config_base_path)
        docker_file_path = Pathname(docker_base_path).join(build[:docker_filename]).cleanpath.to_s

        raise Exceptions::ValidationError, "#{build[:docker_filename]} does not exist. [#{docker_file_path}]" unless File.file?(docker_file_path)

        validate_path!(docker_base_path)
        validate_path!(docker_file_path)

        @logger.info("Detect docker build path [#{docker_base_path}]")

        base_command = build_base_command(repository_name, tag, docker_file_path, platform:, cache:)

        command = [*base_command, *build[:build_args], docker_base_path]
        filtered_command = [*base_command, *build[:build_args_filtered], docker_base_path].join(' ')

        start_time = Time.now
        exit_code = Genova::Command::Executor.call(command, @logger, filtered_command:)

        raise Exceptions::ImageBuildError, "Image #{repository_name} build failed. Please check build log for details." unless exit_code.zero?

        end_time = Time.now
        build_time = (end_time - start_time).round(2)

        @logger.info("Docker build time: #{build_time} seconds.")

        build_time
      end

      # The build fails if the cache is exported without the containerd image store.
      def cache_supported?
        return true if ::Docker.info['DriverStatus'].to_a.include?(['driver-type', CONTAINERD_DRIVER_TYPE])

        @logger.warn('The build cache is not used because the containerd image store is not enabled in Docker.')
        false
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
      def build_base_command(repository_name, tag, docker_file_path, platform:, cache:)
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
        command.push(*build_cache_options(cache)) if cache

        command
      end

      def build_cache_options(cache)
        [
          '--cache-from', "type=registry,ref=#{cache}",
          # The deployment does not depend on the cache, so a failure to export it is ignored.
          '--cache-to', "type=registry,ref=#{cache},mode=max,image-manifest=true,oci-mediatypes=true,ignore-error=true"
        ]
      end

      def parse_build_string(context)
        {
          build_args: [],
          build_args_filtered: [],
          context: context || '.',
          docker_filename: 'Dockerfile'
        }
      end

      def parse_build_hash(build)
        result = {
          build_args: [],
          build_args_filtered: [],
          context: build[:context] || '.',
          docker_filename: build[:dockerfile] || 'Dockerfile'
        }

        if build[:target].present?
          target_option = ['--target', build[:target].to_s]

          result[:build_args] += target_option
          result[:build_args_filtered] += target_option
        end

        if build[:args].is_a?(Hash)
          build[:args].each do |key, value|
            if @cipher.encrypt_format?(value)
              result[:build_args] += ['--build-arg', "#{key}=#{@cipher.decrypt(value)}"]
              result[:build_args_filtered] += ['--build-arg', "#{key}={FILTERD}"]
            else
              arg = ['--build-arg', "#{key}=#{value}"]

              result[:build_args] += arg
              result[:build_args_filtered] += arg
            end
          end
        end

        if build[:secret_args].is_a?(Hash)
          build[:secret_args].each do |key, value|
            raw_value = Genova::Utils::SecretFetcher.call(value)

            result[:build_args] += ['--build-arg', "#{key}=#{raw_value}"]
            result[:build_args_filtered] += ['--build-arg', "#{key}={FILTERD}"]
          end
        end

        result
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
