# frozen_string_literal: true

require "uri"
require "road"
require_relative "../content"
require_relative "../tokens"

module Campfire
  module UI
    # Turns a stored message body into page HTML: mentions, link previews and plain links.
    # Adapted from makevoid/once-campfire-roda.
    module RichText
      EMBED = "application/vnd.actiontext.opengraph-embed"
      MENTION = "application/vnd.campfire.mention"
      LINK = %r{https?://[^\s<>]+|\bwww\.[^\s<>]+|\b[\w.+-]+@[\w.-]+\.[a-z]{2,}\b}i
      VERBATIM = %w[a pre code].freeze
      TRAILING = ".,!?;:)"

      @finder = nil

      Embed = Struct.new(:href, :image, :title, :description)

      # finder answers find(user_id) with a Person, or nil.
      def self.people=(finder)
        @finder = finder
      end

      def self.render(body)
        fragment = Nokogiri::HTML5.fragment(body)
        # Rails stores what the editor sent and cleans it when rendering, so its rows need this.
        Content.clean(fragment)
        if body.include?("<action-text-attachment")
          nodes = fragment.css("action-text-attachment").to_a
          remove_solo_link(fragment, nodes)
          nodes.each { |node| node.replace(attachment(node)) }
        end
        fragment.children.to_a.each { |node| autolink(node, fragment.document) } if body.match?(LINK)
        fragment.to_html
      end

      # The body for the editor: attachments keep their data and carry their HTML along.
      def self.editable(body)
        fragment = Nokogiri::HTML5.fragment(body)
        Content.clean(fragment)
        fragment.css("action-text-attachment").to_a.each do |node|
          html = attachment(node)
          type = node["content-type"].to_s == EMBED ? EMBED : MENTION
          node.attribute_nodes.each { |attribute| node.remove_attribute(attribute.name) unless attribute.name == "sgid" }
          node["content-type"] = type
          node["content"] = html
        end
        fragment.to_html
      end

      def self.attachment(node)
        return Views.action_text_opengraph_embed(embed: embed_from(node)) if node["content-type"].to_s == EMBED
        id = Tokens.verify(node["sgid"].to_s, "mention").to_i
        person = id > 0 && !@finder.nil? ? @finder.find(id) : nil
        return %(<span class="attachment attachment--missing">Missing attachment</span>) if person.nil?
        Views.users_mention(user: person)
      end

      def self.embed_from(node)
        unless node["filename"].to_s.empty?
          return Embed.new(web_url(node["href"].to_s), web_url(node["url"].to_s), node["filename"].to_s, node["caption"].to_s)
        end
        content = Nokogiri::HTML5.fragment(node["content"].to_s)
        title = content.at_css(".og-embed__title")
        link = content.at_css(".og-embed__title a")
        image = content.at_css(".og-embed__image img")
        description = content.at_css(".og-embed__description")
        heading = link.nil? ? title : link
        Embed.new(link.nil? ? "" : web_url(link["href"].to_s), image.nil? ? "" : web_url(image["src"].to_s),
          heading.nil? ? "" : heading.text.strip, description.nil? ? "" : description.text.strip)
      end

      # value when it is an http(s) address with a public-looking host name, else "".
      def self.web_url(value)
        match = value.match(%r{\Ahttps?://([^/?#]+)}i)
        return "" if match.nil?
        host = match[1].to_s.downcase
        return "" if host.include?("@") || host.include?("%")
        host = host.split(":").first.to_s.delete_suffix(".")
        label = host.split(".").last.to_s
        return "" unless host.include?(".") && label.match?(/[a-z]/) && !label.start_with?("0x")
        value
      end

      # A message that is only a link and its preview shows just the preview.
      def self.remove_solo_link(fragment, nodes)
        embeds = nodes.select { |node| node["content-type"].to_s == EMBED }
        return unless embeds.length == 1 && nodes.length == 1
        url = embed_from(embeds[0]).href
        return if url.empty? || same_page(fragment.text.strip) != same_page(url)
        fragment.children.to_a.each { |child| child.remove unless holds?(child, embeds[0]) }
        fragment.css("a").to_a.each { |link| link.remove }
      end

      def self.holds?(node, wanted) = node == wanted || !node.css("action-text-attachment").to_a.empty?

      def self.same_page(url)
        match = url.match(%r{\Ahttps?://(?:x|twitter)\.com(/[^?#]*)}i)
        match.nil? ? url : "https://twitter.com#{match[1]}"
      end

      def self.autolink(node, document)
        if node.text?
          text = node.text
          node.replace(linked(text)) if text.match?(LINK)
        elsif node.element? && !VERBATIM.include?(node.name)
          node.children.to_a.each { |child| autolink(child, document) }
        end
      end

      def self.linked(text)
        html = +""
        rest = text
        while (at = rest.index(LINK))
          found = rest[at, rest.length].to_s[LINK].to_s
          value = found
          value = value[0, value.length - 1].to_s while !value.empty? && TRAILING.include?(value[value.length - 1].to_s)
          html << Road.h(rest[0, at].to_s)
          html << %(<a href="#{Road.h(address(value))}" target="_blank" rel="nofollow noopener noreferrer">#{Road.h(value)}</a>)
          rest = rest[at + value.length, rest.length].to_s
          break if value.empty?
        end
        html << Road.h(rest)
      end

      def self.address(value)
        return "http://#{value}" if value.start_with?("www.")
        value.include?("@") && !value.include?("://") ? "mailto:#{value}" : value
      end
    end
  end
end
