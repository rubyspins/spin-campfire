# frozen_string_literal: true

require "road"
require_relative "../content"
require_relative "../tokens"

module Campfire
  module UI
    # Turns a stored message body into page HTML: mentions, link previews and plain links.
    # Adapted from makevoid/once-campfire-roda.
    module RichText
      extend self

      EMBED = "application/vnd.actiontext.opengraph-embed"
      MENTION = "application/vnd.campfire.mention"
      LINK = %r{https?://[^\s<>]+|\bwww\.[^\s<>]+|\b[\w.+-]+@[\w.-]+\.[a-z]{2,}\b}i
      VERBATIM = %w[a pre code].freeze
      TRAILING = ".,!?;:)"
      # What Rails lets through when it links a message's addresses: its default safe list
      # plus the editor's formatting. Mentions keep their user id, which our script reads.
      SHOWN_TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p pre samp small span strong sub sup time tt ul var s u table thead tbody tfoot tr th td].freeze
      SHOWN_ATTRIBUTES = %w[abbr alt cite class datetime height href lang name src title width xml:lang data-language].freeze

      @finder = nil

      Embed = Struct.new(:href, :image, :title, :description)

      # finder answers find(user_id) with a Person, or nil.
      def people=(finder)
        @finder = finder
      end

      def render(body)
        return body if Content.plain?(body) && !body.match?(LINK)
        fragment = Nokogiri::HTML5.fragment(body)
        # Rails stores what the editor sent and cleans it when rendering, so its rows need this.
        Content.clean(fragment)
        if body.include?("<action-text-attachment")
          remove_solo_link(fragment, fragment.css("action-text-attachment").to_a)
          fragment.css("action-text-attachment").to_a.each { |node| node.replace(attachment(node)) }
        end
        shown(fragment)
        fragment.children.to_a.each { |node| autolink(node, fragment.document) } if body.match?(LINK)
        fragment.to_html
      end

      # The body for the editor: attachments keep their data and carry their HTML along.
      def editable(body)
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

      def attachment(node)
        return Views.action_text_opengraph_embed(embed: embed_from(node)) if node["content-type"].to_s == EMBED
        id = Tokens.mentioned_user(node["sgid"].to_s)
        person = id > 0 && !@finder.nil? ? @finder.find(id) : nil
        return %(<span class="attachment attachment--missing">Missing attachment</span>) if person.nil?
        Views.users_mention(user: person)
      end

      def embed_from(node)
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
      def web_url(value)
        match = value.match(%r{\Ahttps?://([^/?#]+)}i)
        return "" if match.nil?
        host = match[1].to_s.downcase
        return "" if host.include?("@") || host.include?("%")
        host = host.split(":").first.to_s.delete_suffix(".")
        label = host.split(".").last.to_s
        return "" unless host.include?(".") && label.match?(/[a-z]/) && !label.start_with?("0x")
        value
      end

      # A message that is only a link and its preview shows just the preview. Like Rails, the
      # message's plain text has to be exactly the link, so a space after it keeps the link.
      def remove_solo_link(fragment, nodes)
        embeds = nodes.select { |node| node["content-type"].to_s == EMBED }
        return unless embeds.length == 1
        url = embed_from(embeds[0]).href
        text = chomped(fragment.children.to_a.map { |child| plain_text(child) }.join)
        return if url.empty? || same_page(text) != same_page(url)
        divs = fragment.css("div").to_a
        if divs.empty?
          fragment.css("p").to_a.each { |node| node.remove if node.css("action-text-attachment").to_a.empty? }
        else
          embed = embeds[0].dup
          divs.each do |div|
            div.children.to_a.each { |child| child.remove }
            div.add_child(embed.dup)
          end
        end
      end

      # The text Action Text's to_plain_text gives, as far as a lone link can tell it apart.
      def plain_text(node)
        return chomped(node.text) if node.text?
        inner = node.children.to_a.map { |child| plain_text(child) }.join
        case node.name
        when "action-text-attachment", "script", "style" then ""
        when "p", "h1", "ul", "ol" then "#{chomped(inner)}\n\n"
        when "blockquote" then "“#{chomped(inner)}”\n\n"
        when "div" then "#{chomped(inner)}\n"
        when "li" then "• #{chomped(inner)}\n"
        when "br" then "\n"
        else inner
        end
      end

      # Strips what Rails strips before it shows a message, such as link previews' wrappers.
      def shown(node)
        node.children.to_a.each do |child|
          next unless child.element?
          shown(child)
          if SHOWN_TAGS.include?(child.name)
            mention = child.name == "span" && child["class"].to_s == "mention"
            child.attribute_nodes.to_a.each do |attribute|
              keep = SHOWN_ATTRIBUTES.include?(attribute.name) || (mention && attribute.name == "data-user-id")
              child.remove_attribute(attribute.name) unless keep
            end
          else
            child.replace(child.children)
          end
        end
      end

      def chomped(text) = text.sub(/\n+\z/, "")

      def same_page(url)
        match = url.match(%r{\Ahttps?://(?:x|twitter)\.com(/[^?#]*)}i)
        match.nil? ? url : "https://twitter.com#{match[1]}"
      end

      def autolink(node, document)
        if node.text?
          text = node.text
          node.replace(linked(text)) if text.match?(LINK)
        elsif node.element? && !VERBATIM.include?(node.name)
          node.children.to_a.each { |child| autolink(child, document) }
        end
      end

      def linked(text)
        html = +""
        rest = text
        while (at = rest.index(LINK))
          found = rest[at, rest.length].to_s[LINK].to_s
          value = found
          value = value[0, value.length - 1].to_s while !value.empty? && TRAILING.include?(value[value.length - 1].to_s)
          html << Road.h(rest[0, at].to_s)
          html << %(<a href="#{Road.h(address(value))}" target="_blank">#{Road.h(value)}</a>)
          rest = rest[at + value.length, rest.length].to_s
          break if value.empty?
        end
        html << Road.h(rest)
      end

      def address(value)
        return "http://#{value}" if value.start_with?("www.")
        value.include?("@") && !value.include?("://") ? "mailto:#{value}" : value
      end
    end
  end
end
