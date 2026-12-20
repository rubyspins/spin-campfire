require "nokogiri"

module Campfire
  class Error < StandardError; end

  # From makevoid/once-campfire-roda. Store safe editor markup, keeping typed attachment data for reconstruction by
  # the renderer. Author-supplied attachment HTML is never inserted into a page.
  class Content
    TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i ins kbd li ol p pre samp small span
              strong sub sup time tt ul var s u mark table thead tbody tfoot tr th td figure figcaption action-text-attachment].freeze
    DROP = %w[script style iframe object embed svg math template].freeze
    ATTRIBUTES = %w[class title dir lang datetime cite start reversed value colspan rowspan abbr scope data-language].freeze
    ATTACHMENT_ATTRIBUTES = %w[sgid content-type content url href filename caption].freeze
    MAX_BYTES = 100_000
    attr_reader :html, :text

    # Printable ASCII without markup, entities or characters normalized by HTML5.
    def self.plain?(body) = !body.match?(/[^ -~]|[<>&]/)

    def empty? = text.empty? && !@embedded

    # The block gives the name behind an attachment's signed id, or "".
    def initialize(body)
      body = Content.checked_body(body)
      if Content.plain?(body)
        keep_plain(body)
        return
      end
      fragment = Nokogiri::HTML5.fragment(body)
      Content.clean(fragment)
      @html = fragment.to_html.freeze
      attachments = fragment.css("action-text-attachment")
      @embedded = !attachments.empty?
      names = attachments.map { |node| block_given? ? yield(node["sgid"].to_s).to_s : "" }
      @text = Content.text_of(fragment, attachments, names)
    end

    # body as UTF-8, or Error when it is too large or not valid UTF-8.
    def self.checked_body(body)
      raise Error, "Message is too large" if body.to_s.bytesize > MAX_BYTES

      body = body.to_s.dup.force_encoding(Encoding::UTF_8)
      raise Error, "Message must use valid UTF-8" unless body.valid_encoding?

      body
    end

    # The fragment as plain text: attachments become "@name", blocks and <br> end lines.
    def self.text_of(fragment, attachments, names)
      document = fragment.document
      attachments.each_with_index do |node, index|
        name = names[index]
        node.replace(Nokogiri::XML::Text.new(name.empty? ? "" : "@#{name}", document))
      end
      fragment.css("br").each { |node| node.replace("\n") }
      fragment.css("p,div,li,pre,blockquote,tr").each { |node| node.add_next_sibling(Nokogiri::XML::Text.new("\n", document)) }
      fragment.text.strip.freeze
    end

    # Removes everything but safe editor markup, in place.
    def self.clean(fragment)
      elements = []
      fragment.children.each { |child| child.traverse { |node| elements << node if node.element? } }
      elements.each { |node| clean_element(node) }
    end

    def self.clean_element(node)
      tag = node.name
      if DROP.include?(tag)
        node.remove
      elsif TAGS.include?(tag)
        node.attribute_nodes.each { |attribute| node.remove_attribute(attribute.name) unless keep_attribute?(tag, attribute) }
        node["rel"] = "nofollow noopener noreferrer" if tag == "a"
      else
        node.replace(node.children)
      end
    end

    # :reek:ControlParameter: the tag picks which list applies
    def self.keep_attribute?(tag, attribute)
      name = attribute.name
      return ATTACHMENT_ATTRIBUTES.include?(name) if tag == "action-text-attachment"
      return safe_url?(attribute.value) if name == "href" || name == "cite"

      ATTRIBUTES.include?(name)
    end

    def self.safe_url?(value)
      value.match?(%r{\A(?:https?://|mailto:|/(?!/)|#)}i)
    end

    private

    def keep_plain(body)
      @html = body.freeze
      @text = body.strip.freeze
      @embedded = false
    end
  end
end
