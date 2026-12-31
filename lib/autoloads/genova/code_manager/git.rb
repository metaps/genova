module Genova
  module CodeManager
    class Git
      attr_reader :repos_path, :base_path

      # GitHub repository names consist of alphanumerics, '-', '_' and '.', and cannot be '.' or '..'.
      REPOSITORY_NAME_PATTERN = /\A(?!\.{1,2}\z)[A-Za-z0-9_.-]+\z/

      FETCH_ATTEMPTS = 3

      def initialize(repository, options = {})
        raise Exceptions::InvalidArgumentError, "Invalid repository name. [#{repository}]" unless repository.to_s.match?(REPOSITORY_NAME_PATTERN)
        raise Exceptions::InvalidArgumentError, "Invalid branch name. [#{options[:branch]}]" if options[:branch].to_s.start_with?('-')
        raise Exceptions::InvalidArgumentError, "Invalid tag name. [#{options[:tag]}]" if options[:tag].to_s.start_with?('-')

        @account = Settings.github.account
        @branch = options[:branch]
        @tag = options[:tag]
        @logger = options[:logger] || ::Logger.new($stdout, level: Settings.logger.level)
        @repository = repository
        @repos_path = Rails.root.join('tmp/repos', @account, @repository).to_s

        name_or_alias = options[:alias].present? ? options[:alias] : @repository
        @repository_config = Genova::Config::SettingsHelper.find_repository(name_or_alias)

        @base_path = @repository_config.nil? || @repository_config[:base_path].nil? ? @repos_path : Pathname(@repos_path).join(@repository_config[:base_path]).to_s

        Genova::Github::TokenAuth.enabled? ? Genova::Github::TokenAuth.configure : configure_ssh
      end

      def update
        git = client

        @logger.info("Git checkout: #{@branch}")

        if @branch.present?
          checkout = @branch
          reset_hard = "origin/#{@branch}"
        else
          checkout = "refs/tags/#{@tag}"
          reset_hard = "refs/tags/#{@tag}"
        end

        git.fetch(prune: true)
        git.clean(force: true, d: true)
        git.checkout(checkout)
        git.reset_hard(reset_hard)

        commit_id = git.log(1).to_s
        @logger.info("Latest commit ID: #{commit_id}")

        commit_id
      end

      def update_submodule(latest_submodule)
        client.submodule_update(latest_submodule)
      end

      def deploy_config
        Genova::Config::DeployConfig.new(fetch_config('config/deploy.yml'))
      end

      def task_definition_config_path(path)
        full_path = File.expand_path(Pathname(@base_path).join(path).to_s)
        validate_path!(full_path)

        full_path
      end

      def origin_branches
        git = client
        fetch_with_retry(git)

        branches = []

        git.branches.remote.each do |branch|
          next if branch.name.include?('->')

          branches << branch.name
        end

        branches
      end

      def origin_tags
        git = client
        git.fetch(prune: true)

        tags = []

        git.tags.each do |tag|
          tags << tag.name
        end

        tags
      end

      def origin_last_commit
        git = client
        git.fetch(prune: true)

        if @branch.present?
          git.remote.branch(@branch).gcommit.log(1).first.to_s
        else
          git.tag(@tag).sha
        end
      end

      def find_commit(tag)
        git = client
        git.fetch(prune: true)
        git.tag(tag).sha
      rescue StandardError
        nil
      end

      def release(tag, commit)
        git = client
        git.add_tag(tag, commit)
        git.push('origin', "refs/tags/#{tag}")
      end

      def default_branch
        git = client

        match = git.remote_show_origin.match(/HEAD branch:\s*(.+)/)
        return nil if match.nil?

        match[1]
      end

      private

      def configure_ssh
        ::Git.configure do |config|
          path = Rails.root.join(ENV.fetch('SSH_PRIVATE_KEY', nil)).to_s
          raise IOError, "File does not exist. [#{path}]" unless File.file?(path)

          config.git_ssh = Rails.root.join('.ssh/git-ssh.sh').to_s
        end
      end

      def fetch_config(path)
        path = Pathname(@repository_config[:base_path]).join(path).cleanpath.to_s if @repository_config.present? && @repository_config[:base_path].present?
        full_path = "#{repos_path}/#{path}"
        validate_path!(full_path)
        config = File.read(full_path)

        YAML.safe_load(config, permitted_classes: [Symbol, Date, Time], aliases: true).deep_symbolize_keys
      end

      # Prevents a repository from reading files of other repositories.
      def validate_path!(path)
        return if realpath_or_expand(path).start_with?("#{realpath_or_expand(@repos_path)}/")

        raise Exceptions::ValidationError, "Path is outside the repository. [#{path}]"
      end

      def realpath_or_expand(path)
        File.realpath(path)
      rescue Errno::ENOENT
        File.expand_path(path)
      end

      def clone
        return if File.file?("#{@repos_path}/.git/config")

        FileUtils.rm_rf(@repos_path)
        uri = Genova::Github::Client.new(@repository).build_clone_uri
        @logger.info("Git clone: #{uri}")

        ::Git.clone(uri, '', branch: @branch, path: @repos_path, recursive: true)
      end

      # Branches are listed before a deployment is confirmed, which then fetches on its own. A
      # transient failure here would block a deployment that could succeed, so it is retried.
      def fetch_with_retry(git)
        attempt = 0

        begin
          attempt += 1
          git.fetch(prune: true)
        rescue ::Git::Error => e
          raise e if attempt >= FETCH_ATTEMPTS

          @logger.warn("Git fetch failed, retrying (#{attempt}/#{FETCH_ATTEMPTS}): #{e.message}")
          sleep(attempt)
          retry
        end
      end

      def client
        clone

        @logger.info("Git open: #{@repos_path}")

        ::Git.open(@repos_path, log: @logger)
      end
    end
  end
end
