require "spec_helper"
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/tokens"

module TokensHelpers
  Tokens = Campfire::Tokens

  def base64(text) = [text].pack("m0")

  def mentioned(json) = Tokens.mentioned_user("#{base64(json)}--unsigned")
end

include TokensHelpers

describe "Tokens" do
  it "a token is valid only for its purpose and time" do
    expect(Tokens.verify(Tokens.generate("a:b", "stream"), "stream")).to eq("a:b")
    expect(Tokens.verify(Tokens.generate("7", "stream"), "avatar")).to be_empty
    expect(Tokens.verify(Tokens.generate("7", "avatar", Time.now.to_i - 1), "avatar")).to be_empty
    ["", "--", "a--b", "x" * 5000, "#{Tokens.generate("7", "avatar")}0"].each { |token| expect(Tokens.verify(token, "avatar")).to be_empty }
  end

  # Nobody signs a mention, so it can hold anything.
  it "a mention names a user or nobody" do
    expect(Tokens.mentioned_user(Tokens.mention(42))).to eq(42)
    expect(mentioned(%({"_rails":{"message":"#{base64("\x04\bI\"\xFFgid://campfire/User/12?x")}"}}))).to eq(12)
    expect(mentioned(%({"_rails":{"data":"gid://campfire/Room/3","x":"gid://campfire/User/4"}}))).to eq(0)
    expect(mentioned(%({"_rails":{"data":"gid://campfire/User/#{"9" * 19}"}}))).to eq(0)
    expect(mentioned("\xFF\xFE")).to eq(0)
    expect(mentioned(%({"_rails":{"message":"))).to eq(0)
  end
end
