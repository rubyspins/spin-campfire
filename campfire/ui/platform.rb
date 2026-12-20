module Campfire
  module UI
    # The visitor's browser and system, for the notification help.
    class Platform
      SYSTEMS = {"Android" => "Android", "iPad" => "iPad", "iPhone" => "iPhone", "Macintosh" => "macOS", "Windows" => "Windows"}.freeze
      # The first that matches wins.
      BROWSERS = {
        %r{Edge/[\d.]+\s*\z} => "Edge",
        %r{OPR/|\AOpera} => "Opera",
        %r{Vivaldi/} => "Vivaldi",
        %r{(?:\A|\s)(?:Chrome|CriOS)/} => "Chrome",
        /AppleWebKit/ => "Safari",
        %r{\AMozilla.*Firefox/} => "Firefox"
      }.freeze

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
        _, system = SYSTEMS.find { |name, _system| platform.include?(name) }
        return system if system

        cros = comments.find { |part| part.start_with?("CrOS") }
        return "ChromeOS #{cros.split(" ").last}" if cros

        @agent.include?("Linux") ? "Linux" : "operating system"
      end

      private

      def agent_browser
        _, name = BROWSERS.find { |pattern, _name| @agent.match?(pattern) }
        return @agent.split(%r{[/ ]}).first.to_s if name.nil?

        name == "Safari" && mentions?("Android") ? "Android" : name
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

        return "ChromeOS" if %w[Chrome Vivaldi].include?(name) && mentions?("CrOS")

        %w[Chrome Vivaldi Safari Android].include?(name) && mentions?("Android") ? "Android" : first
      end

      def mentions?(word) = comments.any? { |part| part.include?(word) }

      def comments = @agent[/\(([^)]*)\)/, 1].to_s.split(";").map(&:strip)
    end
  end
end
