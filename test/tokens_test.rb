require "test_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/tokens"

class TokensTest < Minitest::Test
  Tokens = Campfire::Tokens

  def test_a_token_is_valid_only_for_its_purpose_and_time
    assert_equal "a:b", Tokens.verify(Tokens.generate("a:b", "stream"), "stream")
    assert_empty Tokens.verify(Tokens.generate("7", "stream"), "avatar")
    assert_empty Tokens.verify(Tokens.generate("7", "avatar", Time.now.to_i - 1), "avatar")
    ["", "--", "a--b", "x" * 5000, "#{Tokens.generate("7", "avatar")}0"].each { |token| assert_empty Tokens.verify(token, "avatar") }
  end

  # Nobody signs a mention, so it can hold anything.
  def test_a_mention_names_a_user_or_nobody
    assert_equal 42, Tokens.mentioned_user(Tokens.mention(42))
    assert_equal 12, mentioned(%({"_rails":{"message":"#{base64("\x04\bI\"\xFFgid://campfire/User/12?x")}"}}))
    assert_equal 0, mentioned(%({"_rails":{"data":"gid://campfire/Room/3","x":"gid://campfire/User/4"}}))
    assert_equal 0, mentioned(%({"_rails":{"data":"gid://campfire/User/#{"9" * 19}"}}))
    assert_equal 0, mentioned("\xFF\xFE")
    assert_equal 0, mentioned(%({"_rails":{"message":"))
  end

  private

  def base64(text) = [text].pack("m0")
  def mentioned(json) = Tokens.mentioned_user("#{base64(json)}--unsigned")
end
