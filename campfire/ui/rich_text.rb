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
      SHOWN_TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p
                      pre samp small span strong sub sup time tt ul var s u table thead tbody tfoot tr th td].freeze
      SHOWN_ATTRIBUTES = %w[abbr alt cite class datetime height href lang name src title width xml:lang data-language].freeze
      BLOCK_TEXT = { "p" => ["", "\n\n"], "h1" => ["", "\n\n"], "ul" => ["", "\n\n"], "ol" => ["", "\n\n"],
                    "blockquote" => ["“", "”\n\n"], "div" => ["", "\n"], "li" => ["• ", "\n"] }.freeze
      NO_TEXT = %w[action-text-attachment script style].freeze

      @finder = nil
      Embed = Struct.new(:href, :image, :title, :description)

      def people=(finder)
        @finder = finder
      end

      def render(body)
        return body if Content.plain?(body) && !body.match?(LINK)

        fragment = Nokogiri::HTML5.fragment(body)
        Content::POLICY.clean(fragment)
        if body.include?("<action-text-attachment")
          remove_solo_link(fragment, fragment.css("action-text-attachment").to_a)
          fragment.css("action-text-attachment").to_a.each { |node| node.replace(attachment(node)) }
        end
        shown(fragment)
        fragment.children.to_a.each { |node| autolink(node) } if body.match?(LINK)
        fragment.to_html
      end

      def editable(body)
        fragment = Nokogiri::HTML5.fragment(body)
        Content::POLICY.clean(fragment)
        fragment.css("action-text-attachment").to_a.each do |node|
          html = attachment(node)
          type = node["content-type"].to_s == EMBED ? EMBED : MENTION
          node.attribute_nodes.each { |attribute| node.remove_attribute(attribute.name) unless attribute.name == "sgid" }
          node["content-type"] = type
          node["content"] = html
        end
        fragment.to_html
      end

      def person(id) = id > 0 && !@finder.nil? ? @finder.find(id) : nil

      def attachment(node)
        return Views.action_text_opengraph_embed(embed: embed_from(node)) if node["content-type"].to_s == EMBED

        found = person(Tokens.mentioned_user(node["sgid"].to_s))
        found.nil? ? %(<span class="attachment attachment--missing">Missing attachment</span>) : Views.users_mention(user: found)
      end

      def embed_from(node)
        filename = node["filename"].to_s
        return Embed.new(web_url(node["href"].to_s), web_url(node["url"].to_s), filename, node["caption"].to_s) unless filename.empty?

        og_embed(node["content"].to_s)
      end

      # One person's preview must not break the room for everyone, so one that can't be read shows nothing.
      def og_embed(html)
        content = Content.parsed(html)
        link = content.at_css(".og-embed__title a")
        image = content.at_css(".og-embed__image img")
        Embed.new(link ? web_url(link["href"].to_s) : "", image ? web_url(image["src"].to_s) : "",
          stripped_text(link || content.at_css(".og-embed__title")), stripped_text(content.at_css(".og-embed__description")))
      rescue Error
        Embed.new("", "", "", "")
      end

      def stripped_text(node) = node.nil? ? "" : node.text.strip

      def web_url(value)
        match = value.match(%r{\Ahttps?://([^/?#]+)}i) or return ""

        host = match[1].to_s.downcase
        return "" if host.include?("@") || host.include?("%")

        host = host.split(":").first.to_s.delete_suffix(".")
        label = host.split(".").last.to_s
        host.include?(".") && label.match?(/[a-z]/) && !label.start_with?("0x") ? value : ""
      end

      def remove_solo_link(fragment, nodes)
        embeds = nodes.select { |node| node["content-type"].to_s == EMBED }
        return unless embeds.length == 1 && solo_link?(fragment, embeds[0])

        divs = fragment.css("div").to_a
        return fragment.css("p").to_a.each { |node| node.remove if node.css("action-text-attachment").to_a.empty? } if divs.empty?

        embed = embeds[0].dup
        divs.each { |div| only_child(div, embed.dup) }
      end

      def only_child(element, node)
        element.children.to_a.each(&:remove)
        element.add_child(node)
      end

      def solo_link?(fragment, embed)
        url = embed_from(embed).href
        text = chomped(fragment.children.to_a.map { |child| plain_text(child) }.join)
        !url.empty? && same_page(text) == same_page(url)
      end

      def plain_text(node)
        return chomped(node.text) if node.text?

        name = node.name
        return "" if NO_TEXT.include?(name)
        return "\n" if name == "br"

        inner = node.children.to_a.map { |child| plain_text(child) }.join
        wrap = BLOCK_TEXT[name]
        wrap.nil? ? inner : "#{wrap[0]}#{chomped(inner)}#{wrap[1]}"
      end

      def shown(node)
        node.children.to_a.each do |child|
          next unless child.element?

          shown(child)
          SHOWN_TAGS.include?(child.name) ? strip_attributes(child) : child.replace(child.children)
        end
      end

      def strip_attributes(element)
        mention = element.name == "span" && element["class"].to_s == "mention"
        element.attribute_nodes.to_a.each do |attribute|
          name = attribute.name
          element.remove_attribute(name) unless SHOWN_ATTRIBUTES.include?(name) || (mention && name == "data-user-id")
        end
      end

      def chomped(text) = text.sub(/\n+\z/, "")

      def same_page(url)
        match = url.match(%r{\Ahttps?://(?:x|twitter)\.com(/[^?#]*)}i)
        match.nil? ? url : "https://twitter.com#{match[1]}"
      end

      def autolink(node)
        if node.text?
          node.replace(linked(node.text)) if node.text.match?(LINK)
        elsif node.element? && !VERBATIM.include?(node.name)
          node.children.to_a.each { |child| autolink(child) }
        end
      end

      def linked(text)
        html = +""
        rest = text
        while (at = rest.index(LINK))
          value = trimmed(rest[at, rest.length].to_s[LINK].to_s)
          html << Road.h(rest[0, at].to_s) << link_tag(value)
          rest = rest[at + value.length, rest.length].to_s
          break if value.empty?
        end
        html << Road.h(rest)
      end

      def trimmed(value)
        value = value.chop while !value.empty? && TRAILING.include?(value[-1])
        value
      end

      def link_tag(value) = %(<a href="#{Road.h(address(value))}" target="_blank">#{Road.h(value)}</a>)

      def address(value)
        return "http://#{value}" if value.start_with?("www.")

        value.include?("@") && !value.include?("://") ? "mailto:#{value}" : value
      end
    end
  end
end
