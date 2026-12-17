# frozen_string_literal: true

require "json"
require "socket"
require "websocket/driver"

# A browser tab's Action Cable socket.
class CableClient
  # refused: why the handshake failed. closed: the close code.
  attr_reader :url, :frames, :refused, :closed

  def initialize(port, cookie, origin: nil)
    @url = "ws://127.0.0.1:#{port}/cable"
    @io = TCPSocket.new("127.0.0.1", port)
    @frames = []
    @driver = WebSocket::Driver.client(self, {protocols: %w[actioncable-v1-json actioncable-unsupported]})
    @driver.set_header("Cookie", cookie)
    @driver.set_header("Origin", origin) if origin
    @driver.on(:error) { |event| @refused = event.message }
    @driver.on(:close) { |event| @closed = event.code }
    @driver.on(:message) { |event| @frames << JSON.parse(event.data) }
    @driver.start
  end

  def write(data) = @io.write(data)
  def protocol = @driver.protocol
  def close = @io.close

  def command(name, channel, **params)
    identifier = JSON.generate({channel: channel, **params})
    @driver.text(JSON.generate({command: name, identifier: identifier}))
    identifier
  end

  # Asks for a channel and returns its identifier once the server confirms.
  def join(channel, **params)
    identifier = command("subscribe", channel, **params)
    wait { |frame| frame["type"] == "confirm_subscription" && frame["identifier"] == identifier } or raise "#{channel} not confirmed"
    identifier
  end

  def leave(identifier) = send_text(JSON.generate({command: "unsubscribe", identifier: identifier}))
  def perform(identifier, action) = send_text(JSON.generate({command: "message", identifier: identifier, data: JSON.generate({action: action})}))
  def send_text(text) = @driver.text(text)

  # What the channel behind identifier sends, once the block accepts it.
  def message(identifier, seconds = 5)
    frame = wait(seconds) { |found| found["identifier"] == identifier && found.key?("message") && yield(found["message"]) }
    frame && frame["message"]
  end

  # Reads until the server hangs up.
  def wait_closed(seconds = 5)
    wait(seconds) { closed || refused }
    closed || refused
  end

  # The first frame the block accepts, or nil after the deadline.
  def wait(seconds = 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until (hit = @frames.find { |frame| yield frame })
      return nil if closed || refused
      return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      next unless @io.wait_readable(0.1)
      data = @io.read_nonblock(65_536, exception: false)
      return nil if data.nil?
      @driver.parse(data) if data.is_a?(String)
    end
    hit
  end

  def wait_type(type, seconds = 5) = wait(seconds) { |frame| frame["type"] == type }
end
