module QA
  module Harness
    class Flow
      DEFAULT_TIMEOUT = 120

      def self.name(value = nil)
        if value.nil?
          @name
        else
          @name = value
        end
      end

      def self.paths(*values)
        if values.empty?
          @paths ||= []
        else
          @paths = values.flatten
        end
      end

      def self.timeout(value = nil)
        if value.nil?
          @timeout || DEFAULT_TIMEOUT
        else
          @timeout = value.to_i
        end
      end

      # Returns true if this flow covers the given path (using FNM_PATHNAME semantics).
      def self.match?(path)
        paths.any? { |pattern| File.fnmatch?(pattern, path, File::FNM_PATHNAME) }
      end

      def run(session)
        raise NotImplementedError, "#{self.class}#run must be implemented"
      end
    end
  end
end
