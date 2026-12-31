module Genova
  module Deploy
    class Transaction
      LOCK_WAIT_INTERVAL = 20
      RELEASE_SCRIPT = "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) end return 0".freeze

      def initialize(repository, options = {})
        @key = "trans_#{Settings.github.account}:#{repository}"
        @repository = repository
        @token = SecureRandom.uuid
        @logger = options[:logger] || ::Logger.new($stdout, level: Settings.logger.level)
        @force = options[:force]
      end

      def begin
        return if Standalone.enabled?

        cancel if @force

        @logger.info('Begin transaction.')

        waiting_time = 0

        until acquire
          raise Exceptions::DeployLockError, 'Transaction conflict release wait timed out.' if waiting_time >= Settings.github.deploy_lock_timeout

          sleep(LOCK_WAIT_INTERVAL)
          waiting_time += LOCK_WAIT_INTERVAL

          @logger.warn("Wait #{LOCK_WAIT_INTERVAL} seconds for the lock to be released because there is already a transaction running. (Elapsed time: #{waiting_time}s)")
        end

        true
      end

      def running?
        return false if Standalone.enabled?

        Genova::RedisPool.get.get(@key) || false
      end

      def commit
        return if Standalone.enabled?

        @logger.info('Complete the transaction.')
        release
      end

      # Unlike `cancel`, does not touch the lock of another deployment.
      def release
        return if Standalone.enabled?

        Genova::RedisPool.get.eval(RELEASE_SCRIPT, keys: [@key], argv: [@token])
      end

      def cancel
        return unless running?

        @logger.info('Cancel transaction.')
        Genova::RedisPool.get.del(@key)
      end

      private

      def acquire
        Genova::RedisPool.get.set(@key, @token, nx: true, ex: Settings.github.deploy_lock_timeout)
      end
    end
  end
end
