require "digest"
require "net/http"
require "socket"
require "tempfile"
require_relative "server"

# A server with one worker that takes a 100 MB file, and the memory that worker uses.
class BigFileApp
  SIZE = 100 * 1024 * 1024
  CHUNK = ("0123456789abcdef" * 65_536).b # 1 MB

  attr_reader :sha

  def initialize(ada_digest:)
    @app = Server::Fresh.new("DISABLE_SSL" => "true", "WORKERS" => "1", "THREADS" => "0", "MAX_UPLOAD_BYTES" => (SIZE * 1.1).to_i.to_s)
    times = { created_at: Server::NOW, updated_at: Server::NOW }
    @app.db[:users].insert(id: 1, name: "Ada", email_address: "ada@example.test", password_digest: ada_digest, **times)
    @app.db[:rooms].insert(id: 1, name: "Big", type: "Rooms::Open", creator_id: 1, **times)
    @app.db[:memberships].insert(room_id: 1, user_id: 1, **times)
    @app.start
    @file = write_file
    @cookie = Net::HTTP.post_form(uri("/session"), { "email_address" => "ada@example.test", "password" => Server::PASSWORD })["set-cookie"].split(";").first
  end

  def port = @app.port

  # A forked worker counts only the pages it has touched, so it first sends and fetches a small file.
  def warm_up
    id = yield(@cookie).body[%r{href="/attachments/(\d+)"}, 1]
    raise "no warm-up file" unless fetch(id) { |res| res.read_body && res.code == "200" }
  end

  # The new attachment's id. The file goes from disk to the socket, never whole in memory.
  def upload
    boundary = "----Campfire#{rand(1 << 64)}"
    head = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"big.bin\"\r\n" \
           "Content-Type: application/octet-stream\r\n\r\n"
    tail = "\r\n--#{boundary}--\r\n"
    status, body = TCPSocket.open("127.0.0.1", port) do |socket|
      socket.write("POST /rooms/1/messages HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nCookie: #{@cookie}\r\n" \
                   "Content-Type: multipart/form-data; boundary=#{boundary}\r\n" \
                   "Content-Length: #{head.bytesize + SIZE + tail.bytesize}\r\nConnection: close\r\n\r\n", head)
      IO.copy_stream(@file.path, socket)
      socket.write(tail)
      socket.read.split("\r\n\r\n", 2)
    end
    raise "upload failed:\n#{status}\n#{@app.log}" unless status.start_with?("HTTP/1.1 200")

    body[%r{href="/attachments/(\d+)"}, 1]
  end

  # How many bytes came back, and their SHA-256.
  def download(id)
    bytes = 0
    digest = Digest::SHA256.new
    fetch(id) do |res|
      raise "wrong length" unless [res.code, res["content-length"]] == ["200", SIZE.to_s]

      res.read_body do |part|
        bytes += part.bytesize
        digest.update(part)
      end
    end
    [bytes, digest.hexdigest]
  end

  def rss_mb = `ps -o rss= -p #{@app.workers.first}`.to_i / 1024.0

  # The most memory the worker used while the block ran.
  def peak_mb_during
    peak = rss_mb
    done = false
    sampler = Thread.new do
      until done
        peak = [peak, rss_mb].max
        sleep 0.02
      end
    end
    yield
    done = true
    sampler.join
    peak
  ensure
    done = true
  end

  def stop
    @app.stop
    @file.close!
  end

  private

  def uri(path) = URI("http://127.0.0.1:#{port}#{path}")

  def fetch(id)
    answer = nil
    Net::HTTP.start("127.0.0.1", port) do |http|
      http.request(Net::HTTP::Get.new("/attachments/#{id}", { "cookie" => @cookie })) { |res| answer = yield(res) }
    end
    answer
  end

  def write_file
    digest = Digest::SHA256.new
    file = Tempfile.new("campfire-big", binmode: true)
    (SIZE / CHUNK.bytesize).times do
      file.write(CHUNK)
      digest.update(CHUNK)
    end
    file.flush
    @sha = digest.hexdigest
    file
  end
end
