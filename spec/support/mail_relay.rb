require "socket"

# A mail server that keeps what it is sent. It has no TLS, so the app needs SMTP_TLS=none.
class MailRelay
  attr_reader :port, :messages
  attr_accessor :answer

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @messages = Queue.new
    @answer = "250 taken"
    @thread = Thread.new { loop { serve(@server.accept) } }
  end

  def stop
    @thread.kill
    @server.close
  end

  # The next message, or nil after some seconds without one.
  def message(seconds = 10) = @messages.pop(timeout: seconds)

  private

  def serve(client)
    recipient = ""
    client.write "220 relay\r\n"
    while (line = client.gets)
      case line
      when /\ARCPT TO:/i
        recipient = line[/<(.+)>/, 1]
        client.write "250 ok\r\n"
      when /\ADATA/i
        client.write "354 go on\r\n"
        body = +""
        while (part = client.gets) && part != ".\r\n"
          body << part
        end
        @messages << {to: recipient, body: body} if @answer.start_with?("250")
        client.write "#{@answer}\r\n"
      when /\AQUIT/i
        client.write "221 bye\r\n"
        break
      else client.write "250 ok\r\n"
      end
    end
  rescue SystemCallError, IOError
    nil
  ensure
    client.close
  end
end
