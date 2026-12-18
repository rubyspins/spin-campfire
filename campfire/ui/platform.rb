# frozen_string_literal: true

module Campfire
  module UI
    # The visitor's browser and system, for the notification help.
    class Platform
      def initialize(agent) = @agent = agent.to_s

      def ios? = @agent.include?("iPhone") || @agent.include?("iPad")
      def android? = @agent.include?("Android")
      def mac? = @agent.include?("Macintosh")
      def windows? = @agent.include?("Windows")
      def desktop? = !ios? && !android?
      # Like Rails, these go by the browser Rails's useragent gem names, so a new Edge counts as Chrome.
      def edge? = browser.include?("Edg")
      def firefox? = browser.match?(/Firefox|FxiOS/)
      def chrome? = browser.include?("Chrome")
      def safari? = browser.include?("Safari")

      def browser = agent_browser

      # How Rails's useragent gem names a push subscription's browser: "Chrome 113.0.0.0 on Macintosh".
      def label = "#{browser} #{agent_version(browser)} on #{agent_platform(browser)}"

      def operating_system
        platform = agent_platform(browser)
        return "Android" if platform.include?("Android")
        return "iPad" if platform.include?("iPad")
        return "iPhone" if platform.include?("iPhone")
        return "macOS" if platform.include?("Macintosh")
        return "Windows" if platform.include?("Windows")
        cros = comments.find { |part| part.start_with?("CrOS") }
        return "ChromeOS #{cros.split(" ").last}" unless cros.nil?
        @agent.include?("Linux") ? "Linux" : "operating system"
      end

      private

      def agent_browser
        return "Edge" if @agent.match?(%r{Edge/[\d.]+\s*\z})
        return "Opera" if @agent.include?("OPR/") || @agent.start_with?("Opera")
        return "Vivaldi" if @agent.include?("Vivaldi/")
        return "Chrome" if @agent.match?(%r{(?:\A|\s)(?:Chrome|CriOS)/})
        return (comments.any? { |part| part.include?("Android") } ? "Android" : "Safari") if @agent.include?("AppleWebKit")
        return "Firefox" if @agent.start_with?("Mozilla") && @agent.include?("Firefox/")
        @agent.empty? ? "" : @agent.split(%r{[/ ]}).first.to_s
      end

      def agent_version(name)
        product = case name
                  when "Chrome" then @agent.include?("CriOS/") ? "CriOS" : "Chrome"
                  when "Opera" then @agent.include?("Version/") ? "Version" : "OPR"
                  when "Safari", "Android" then "Version"
                  else name
                  end
        @agent[%r{(?:\A|[\s)])#{product}/([^\s;)]+)}, 1].to_s
      end

      def agent_platform(name)
        first = comments.first.to_s
        return "Windows" if first.include?("Windows")
        return "" if name == "Firefox" && (first == "compatible" || first == "Mobile")
        if %w[Chrome Vivaldi Safari Android].include?(name)
          return "ChromeOS" if name != "Safari" && name != "Android" && comments.any? { |part| part.include?("CrOS") }
          return "Android" if comments.any? { |part| part.include?("Android") }
        end
        first
      end

      def comments = @agent[/\(([^)]*)\)/, 1].to_s.split(";").map(&:strip)
    end
  end
end
