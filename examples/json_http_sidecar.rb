# frozen_string_literal: true

# Run: ruby -I ruby/engine/lib examples/json_http_sidecar.rb --port 4567
#
# Minimal zero-dependency loopback HTTP/1.1 JSON sidecar wrapping the pure-Ruby
# RBBB reference engine for non-Ruby applications (Python, Node.js, Go, PHP).
#
# Endpoints:
#   GET  /health        -> liveness and specification version metadata
#   POST /decide        -> evaluate one command against configuration + state
#   POST /run_scenario  -> evaluate an ordered command list from initial state
#
# Scope & security boundary:
#   - Binds to 127.0.0.1 by default. Never expose this sidecar directly to the
#     public internet.
#   - Stateless and pure: the calling application still owns TLS, caller
#     authentication, per-bidding-unit concurrency control/locking, durable
#     persistence, idempotency receipts, and separating public vs privileged
#     fields before returning data to bidders.

require "json"
require "optparse"
require "socket"
require_relative "json_stdio_engine"

class RBBBHttpSidecar
  MAX_BODY_BYTES = 1_048_576 # 1 MiB
  MAX_HEADER_LINES = 100

  STATUS_TEXT = {
    200 => "OK",
    400 => "Bad Request",
    404 => "Not Found",
    405 => "Method Not Allowed",
    413 => "Payload Too Large",
    500 => "Internal Server Error"
  }.freeze

  def initialize(host: "127.0.0.1", port: 4567)
    @host = host
    @port = port
    @server = TCPServer.new(@host, @port)
    @wakeup_r, @wakeup_w = IO.pipe
    @running = false
  end

  def bound_port
    @server.addr[1]
  end

  def start
    @running = true
    while @running
      ready = IO.select([@server, @wakeup_r])
      break if ready.nil? || !@running

      if ready[0].include?(@wakeup_r)
        @wakeup_r.read_nonblock(64, exception: false)
        break unless @running
      end
      next unless ready[0].include?(@server)

      client = @server.accept_nonblock(exception: false)
      next if client == :wait_readable

      handle_connection(client)
    end
  rescue IOError, Errno::EBADF
    nil
  ensure
    close_resources
  end

  def stop
    @running = false
    @wakeup_w.write_nonblock(".", exception: false) unless @wakeup_w.closed?
  rescue IOError
    nil
  end

  private

  def close_resources
    [@server, @wakeup_r, @wakeup_w].each do |io|
      io.close unless io.closed?
    rescue IOError
      nil
    end
  end

  def handle_connection(client)
    request_line = client.gets("\r\n", 8192)
    return if request_line.nil? || request_line.strip.empty?

    parts = request_line.strip.split(" ", 3)
    unless parts.length == 3
      return write_json(client, 400, error_body("invalid_request", "malformed HTTP request line"))
    end

    method, raw_path, _version = parts
    path = raw_path.split("?", 2).first
    headers = read_headers(client)
    return write_json(client, 400, error_body("invalid_request", "too many HTTP headers")) if headers.nil?

    status, payload = dispatch(method, path, headers, client)
    write_json(client, status, payload)
  rescue StandardError => e
    write_json(client, 500, error_body("internal_error", e.message))
  ensure
    client.close unless client.closed?
  end

  def read_headers(client)
    headers = {}
    count = 0
    while (line = client.gets("\r\n", 8192))
      break if line == "\r\n" || line == "\n"

      count += 1
      return nil if count > MAX_HEADER_LINES

      name, value = line.split(":", 2)
      next if name.nil? || value.nil?

      headers[name.strip.downcase] = value.strip
    end
    headers
  end

  def dispatch(method, path, headers, client)
    case path
    when "/health"
      return [405, error_body("method_not_allowed", "use GET /health")] unless method == "GET"

      [200, {
        "ok" => true,
        "engine" => "rbbb",
        "version" => RBBB::VERSION,
        "specification_version" => RBBB::SPECIFICATION_VERSION
      }]
    when "/decide", "/run_scenario"
      return [405, error_body("method_not_allowed", "use POST #{path}")] unless method == "POST"

      body, err = read_body(client, headers)
      return err if err

      parsed = JSON.parse(body)
      unless parsed.is_a?(Hash)
        return [400, error_body("invalid_request", "request body must be a JSON object")]
      end

      op = path == "/decide" ? "decide" : "run_scenario"
      result = RBBBJsonBridge.handle(parsed.merge("op" => op))
      [result["ok"] ? 200 : 400, result]
    else
      [404, error_body("not_found", "unknown path #{path.inspect}; try GET /health, POST /decide, or POST /run_scenario")]
    end
  rescue JSON::ParserError => e
    [400, error_body("invalid_json", e.message)]
  end

  def read_body(client, headers)
    raw_length = headers["content-length"]
    if raw_length.nil? || !/\A\d+\z/.match?(raw_length)
      return [nil, [400, error_body("invalid_request", "missing or invalid Content-Length header")]]
    end

    length = raw_length.to_i
    if length > MAX_BODY_BYTES
      return [nil, [413, error_body("payload_too_large", "body exceeds #{MAX_BODY_BYTES} bytes")]]
    end

    body = length.zero? ? "" : client.read(length)
    if body.nil? || body.bytesize != length
      return [nil, [400, error_body("invalid_request", "truncated request body")]]
    end

    [body, nil]
  end

  def write_json(client, status, payload)
    body = JSON.generate(payload)
    reason = STATUS_TEXT.fetch(status, "Error")
    response = +"HTTP/1.1 #{status} #{reason}\r\n"
    response << "Content-Type: application/json; charset=utf-8\r\n"
    response << "Content-Length: #{body.bytesize}\r\n"
    response << "Connection: close\r\n"
    response << "\r\n"
    response << body
    client.write(response)
  rescue IOError, Errno::EPIPE, Errno::ECONNRESET
    nil
  end

  def error_body(code, message)
    {"ok" => false, "error" => code, "message" => message}
  end
end

if $PROGRAM_NAME == __FILE__
  options = {host: "127.0.0.1", port: 4567}
  OptionParser.new do |parser|
    parser.banner = "Usage: ruby -I ruby/engine/lib examples/json_http_sidecar.rb [options]"
    parser.on("--host HOST", "Bind host (default: 127.0.0.1)") { |v| options[:host] = v }
    parser.on("--port PORT", Integer, "Bind port (default: 4567; 0 for ephemeral)") { |v| options[:port] = v }
  end.parse!

  sidecar = RBBBHttpSidecar.new(host: options[:host], port: options[:port])
  $stdout.sync = true
  $stdout.puts "RBBB HTTP sidecar listening on http://#{options[:host]}:#{sidecar.bound_port} (spec #{RBBB::SPECIFICATION_VERSION}, gem #{RBBB::VERSION})"

  trap("INT") { sidecar.stop }
  trap("TERM") { sidecar.stop }

  sidecar.start
end
