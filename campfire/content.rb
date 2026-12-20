# frozen_string_literal: true
require "nokogiri"

module Campfire
  class Error < StandardError; end

  # From makevoid/once-campfire-roda. Store safe editor markup, keeping typed attachment data for reconstruction by
  # the renderer. Author-supplied attachment HTML is never inserted into a page.
  class Content
    TAGS = %w[a abbr acronym address b big blockquote br cite code dd del dfn div dl dt em h1 h2 h3 h4 h5 h6 hr i ins kbd li ol p pre samp small span strong sub sup time tt ul var s u mark table thead tbody tfoot tr th td figure figcaption action-text-attachment].freeze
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
      raise Error, "Message is too large" if body.to_s.bytesize > MAX_BYTES
      body = body.to_s.dup.force_encoding(Encoding::UTF_8)
      raise Error, "Message must use valid UTF-8" unless body.valid_encoding?
      if Content.plain?(body)
        @html = body.freeze
        @text = body.strip.freeze
        @embedded = false
        return
      end
      fragment = Nokogiri::HTML5.fragment(body)
      Content.clean(fragment)
      @html = fragment.to_html.freeze
      @embedded = !fragment.at_css("action-text-attachment").nil?
      fragment.css("action-text-attachment").each do |node|
        name = block_given? ? yield(node["sgid"].to_s).to_s : ""
        node.replace(Nokogiri::XML::Text.new(name.empty? ? "" : "@#{name}", fragment.document))
      end
      fragment.css("br").each { |node| node.replace("\n") }
      fragment.css("p,div,li,pre,blockquote,tr").each { |node| node.add_next_sibling(Nokogiri::XML::Text.new("\n", fragment.document)) }
      @text = fragment.text.strip.freeze
    end

    # Removes everything but safe editor markup, in place.
    def self.clean(fragment)
      elements = []
      fragment.children.each { |child| child.traverse { |node| elements << node if node.element? } }
      elements.each do |node|
        if DROP.include?(node.name)
          node.remove
        elsif !TAGS.include?(node.name)
          node.replace(node.children)
        else
          node.attribute_nodes.each do |attribute|
            keep = ATTRIBUTES.include?(attribute.name)
            keep = safe_url?(attribute.value) if %w[href cite].include?(attribute.name)
            keep = ATTACHMENT_ATTRIBUTES.include?(attribute.name) if node.name == "action-text-attachment"
            node.remove_attribute(attribute.name) unless keep
          end
          node["rel"] = "nofollow noopener noreferrer" if node.name == "a"
        end
      end
    end

    def self.safe_url?(value)
      value.match?(%r{\A(?:https?://|mailto:|/(?!/)|#)}i)
    end
  end
end
