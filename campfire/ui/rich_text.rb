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
      SHOWN_TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p
                      pre samp small span strong sub sup time tt ul var s u table thead tbody tfoot tr th td].freeze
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
        filename = node["filename"].to_s
        return Embed.new(web_url(node["href"].to_s), web_url(node["url"].to_s), filename, node["caption"].to_s) unless filename.empty?

        og_embed(Nokogiri::HTML5.fragment(node["content"].to_s))
      end

      # A link preview's parts, from the markup the composer stored.
      def og_embed(content)
        link = content.at_css(".og-embed__title a")
        heading = link.nil? ? content.at_css(".og-embed__title") : link
        Embed.new(link.nil? ? "" : web_url(link["href"].to_s), image_url(content), stripped_text(heading),
          stripped_text(content.at_css(".og-embed__description")))
      end

      def image_url(content)
        image = content.at_css(".og-embed__image img")
        image.nil? ? "" : web_url(image["src"].to_s)
      end

      def stripped_text(node) = node.nil? ? "" : node.text.strip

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
        return unless embeds.length == 1 && solo_link?(fragment, embeds[0])

        divs = fragment.css("div").to_a
        if divs.empty?
          fragment.css("p").to_a.each { |node| node.remove if node.css("action-text-attachment").to_a.empty? }
        else
          embed = embeds[0].dup
          divs.each { |div| only_child(div, embed.dup) }
        end
      end

      def solo_link?(fragment, embed)
        url = embed_from(embed).href
        text = chomped(fragment.children.to_a.map { |child| plain_text(child) }.join)
        !url.empty? && same_page(text) == same_page(url)
      end

      def only_child(element, node)
        element.children.to_a.each(&:remove)
        element.add_child(node)
      end

      # What wraps each block's text in Action Text's to_plain_text.
      BLOCK_TEXT = {"p" => ["", "\n\n"], "h1" => ["", "\n\n"], "ul" => ["", "\n\n"], "ol" => ["", "\n\n"],
                    "blockquote" => ["“", "”\n\n"], "div" => ["", "\n"], "li" => ["• ", "\n"]}.freeze
      NO_TEXT = %w[action-text-attachment script style].freeze

      # The text Action Text's to_plain_text gives, as far as a lone link can tell it apart.
      def plain_text(node)
        return chomped(node.text) if node.text?

        name = node.name
        return "" if NO_TEXT.include?(name)
        return "\n" if name == "br"

        inner = node.children.to_a.map { |child| plain_text(child) }.join
        wrap = BLOCK_TEXT[name]
        wrap.nil? ? inner : "#{wrap[0]}#{chomped(inner)}#{wrap[1]}"
      end

      # Strips what Rails strips before it shows a message, such as link previews' wrappers.
      def shown(node)
        node.children.to_a.each do |child|
          next unless child.element?

          shown(child)
          if SHOWN_TAGS.include?(child.name)
            strip_attributes(child)
          else
            child.replace(child.children)
          end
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
          value = trimmed(rest[at, rest.length].to_s[LINK].to_s)
          html << Road.h(rest[0, at].to_s) << link_tag(value)
          rest = rest[at + value.length, rest.length].to_s
          break if value.empty?
        end
        html << Road.h(rest)
      end

      # A link without the punctuation that ends the sentence around it.
      def trimmed(found)
        value = found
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
