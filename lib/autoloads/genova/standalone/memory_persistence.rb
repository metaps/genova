module Genova
  module Standalone
    # `create!`, `save` and `update!` of Mongoid all end up in `insert` or `update_document`.
    module MemoryPersistence
      def insert(options = {})
        return super unless Standalone.enabled?

        self.new_record = false if valid?(:create)
        self
      end

      def reload
        Standalone.enabled? ? self : super
      end

      def push(*args)
        Standalone.enabled? ? self : super
      end

      private

      def update_document(options = {})
        Standalone.enabled? ? valid?(:update) : super
      end
    end
  end
end
