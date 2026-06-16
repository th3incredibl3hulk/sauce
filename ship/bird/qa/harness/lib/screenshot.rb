require "fileutils"

module QA
  module Harness
    class Screenshot
      def initialize(run_dir)
        @run_dir = run_dir
        @counter = 0
        FileUtils.mkdir_p(run_dir)
      end

      def capture(browser, label)
        @counter += 1
        safe_label = label.to_s.gsub(/[^a-z0-9_\-]/i, "-")
        filename = format("%02d-%s.png", @counter, safe_label)
        path = File.join(@run_dir, filename)
        browser.screenshot(path: path, full: true)
        path
      end
    end
  end
end
