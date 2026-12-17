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
      def edge? = @agent.match?(/Edg(e|A|iOS)?\//)
      def firefox? = @agent.include?("Firefox") || @agent.include?("FxiOS")
      def chrome? = !edge? && (@agent.include?("Chrome") || @agent.include?("CriOS"))
      def safari? = !edge? && !firefox? && !chrome? && @agent.include?("Safari")

      def browser
        return "Edge" if edge?
        return "Firefox" if firefox?
        return "Chrome" if chrome?
        safari? ? "Safari" : "Browser"
      end

      def operating_system
        return "iPhone" if @agent.include?("iPhone")
        return "iPad" if @agent.include?("iPad")
        return "Android" if android?
        return "macOS" if mac?
        return "Windows" if windows?
        return "ChromeOS" if @agent.include?("CrOS")
        @agent.include?("Linux") ? "Linux" : "operating system"
      end
    end
  end
end
