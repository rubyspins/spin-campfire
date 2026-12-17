# frozen_string_literal: true

require "json"
require "socket"
require "websocket/driver"

# A browser tab's Action Cable socket.
class CableClient
  attr_reader :url, :frames

  def initialize(port, cookie)
    @url = "ws://127.0.0.1:#{port}/cable"
    @io = TCPSocket.new("127.0.0.1", port)
    @frames = []
    @driver = WebSocket::Driver.client(self, {protocols: %w[actioncable-v1-json actioncable-unsupported]})
    @driver.set_header("Cookie", cookie)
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

  # The first frame the block accepts, or nil after the deadline.
  def wait(seconds = 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until (hit = @frames.find { |frame| yield frame })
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
