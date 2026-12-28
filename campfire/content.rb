require "spin_sanitize"

module Campfire
  class Error < StandardError; end

  # From makevoid/once-campfire-roda. Store safe editor markup, keeping typed attachment data for reconstruction by
  # the renderer. Author-supplied attachment HTML is never inserted into a page.
  class Content
    TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i ins kbd li ol p pre samp small span
              strong sub sup time tt ul var s u mark table thead tbody tfoot tr th td figure figcaption action-text-attachment].freeze
    ATTRIBUTES = %w[class title dir lang datetime cite start reversed value colspan rowspan abbr scope data-language].freeze
    ATTACHMENT_ATTRIBUTES = %w[sgid content-type content url href filename caption].freeze
    POLICY = SpinSanitize::Policy.new(tags: TAGS, attributes: ATTRIBUTES + ["href"], only: { "action-text-attachment" => ATTACHMENT_ATTRIBUTES },
      rel: "nofollow noopener noreferrer")
    MAX_BYTES = 100_000
    attr_reader :html, :text

    def self.plain?(body) = !body.match?(/[^ -~]|[<>&]/)
    def empty? = text.empty? && !@embedded

    def initialize(body)
      body = Content.checked_body(body)
      if Content.plain?(body)
        @html = body.freeze
        @text = body.strip.freeze
        @embedded = false
        return
      end
      fragment = Content.parsed(body)
      POLICY.clean(fragment)
      @html = fragment.to_html.freeze
      attachments = fragment.css("action-text-attachment")
      @embedded = !attachments.empty?
      names = attachments.map { |node| block_given? ? yield(node["sgid"].to_s).to_s : "" }
      @text = Content.text_of(fragment, attachments, names)
    end

    def self.checked_body(body)
      raise Error, "Message is too large" if body.to_s.bytesize > MAX_BYTES

      body = body.to_s.dup.force_encoding(Encoding::UTF_8)
      body.valid_encoding? or raise Error, "Message must use valid UTF-8"

      body
    end

    # Nokogiri refuses HTML nested more than 400 deep.
    def self.parsed(body)
      Nokogiri::HTML5.fragment(body)
    rescue ArgumentError
      raise Error, "Message is nested too deeply"
    end

    def self.text_of(fragment, attachments, names)
      document = fragment.document
      attachments.each_with_index { |node, index| node.replace(Nokogiri::XML::Text.new(names[index].empty? ? "" : "@#{names[index]}", document)) }
      fragment.css("br").each { |node| node.replace("\n") }
      fragment.css("p,div,li,pre,blockquote,tr").each { |node| node.add_next_sibling(Nokogiri::XML::Text.new("\n", document)) }
      fragment.text.strip.freeze
    end
  end
end
