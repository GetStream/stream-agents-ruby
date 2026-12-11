# frozen_string_literal: true

require "test_helper"
require "socket"
require "stringio"
require "tmpdir"
load File.expand_path("../script/generate", __dir__) unless defined?(StreamAgentsSpecGenerator)

class TestGenerate < Minitest::Test
  SAMPLE_SPEC = <<~YAML
    openapi: "3.1.0"
    info:
      title: Sample
      version: "1.2.3"
    paths:
      /v1/widgets/{id}:
        get:
          operationId: getWidget
          parameters:
            - name: id
              in: path
              required: true
              schema: { type: string }
            - name: expand
              in: query
              schema: { type: boolean }
          responses:
            "200":
              description: ok
    components:
      schemas:
        Widget:
          type: object
          required: [id]
          properties:
            id: { type: string }
            name: { type: string }
  YAML

  def serve_once(status_line, body)
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    thread = Thread.new do
      client = server.accept
      client.gets("\r\n\r\n")
      client.write("HTTP/1.1 #{status_line}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      client.close
    ensure
      server.close
    end
    ["http://127.0.0.1:#{port}/openapi.yaml", thread]
  end

  def test_generates_from_local_file_and_checks_cleanly
    Dir.mktmpdir do |dir|
      source = File.join(dir, "source.yaml")
      File.write(source, SAMPLE_SPEC)
      root = File.join(dir, "repo")
      FileUtils.mkdir_p(root)

      out = StringIO.new
      err = StringIO.new
      rc = StreamAgentsSpecGenerator.run([source], root: root, stdout: out, stderr: err)

      assert_equal 0, rc, err.string
      assert_equal SAMPLE_SPEC, File.read(File.join(root, "api/openapi.yaml"))
      generated = File.read(File.join(root, "lib/getstream/agents/generated/spec.rb"))
      assert_includes generated, 'SPEC_VERSION = "1.2.3"'
      assert_includes generated, '"getWidget" => {'
      assert_includes generated, '"Widget" => {'

      check_out = StringIO.new
      check_err = StringIO.new
      assert_equal 0, StreamAgentsSpecGenerator.run(["--check"], root: root, stdout: check_out, stderr: check_err)
      assert_includes check_out.string, "up to date (1 operations)"

      File.write(File.join(root, "lib/getstream/agents/generated/spec.rb"), "# stale\n")
      stale_err = StringIO.new
      assert_equal 1, StreamAgentsSpecGenerator.run(["--check"], root: root, stdout: StringIO.new, stderr: stale_err)
      assert_includes stale_err.string, "out of date"
    end
  end

  def test_generates_from_http_url
    url, thread = serve_once("200 OK", SAMPLE_SPEC)
    Dir.mktmpdir do |root|
      out = StringIO.new
      err = StringIO.new
      rc = StreamAgentsSpecGenerator.run([url], root: root, stdout: out, stderr: err)

      assert_equal 0, rc, err.string
      assert_includes out.string, "updated api/openapi.yaml from #{url}"
      assert_equal SAMPLE_SPEC, File.read(File.join(root, "api/openapi.yaml"))
      assert_includes File.read(File.join(root, "lib/getstream/agents/generated/spec.rb")), '"getWidget"'
    end
  ensure
    thread&.join(5)
  end

  def test_fails_on_http_404
    url, thread = serve_once("404 Not Found", "not found")
    Dir.mktmpdir do |root|
      err = StringIO.new
      rc = StreamAgentsSpecGenerator.run([url], root: root, stdout: StringIO.new, stderr: err)

      assert_equal 1, rc
      assert_includes err.string, "HTTP 404"
      refute File.exist?(File.join(root, "api/openapi.yaml"))
    end
  ensure
    thread&.join(5)
  end

  def test_rejects_missing_file_and_unsupported_scheme
    Dir.mktmpdir do |root|
      err = StringIO.new
      assert_equal 1, StreamAgentsSpecGenerator.run([File.join(root, "nope.yaml")], root: root, stdout: StringIO.new, stderr: err)
      assert_includes err.string, "spec file not found"

      scheme_err = StringIO.new
      assert_equal 1, StreamAgentsSpecGenerator.run(["ftp://example.com/openapi.yaml"], root: root, stdout: StringIO.new, stderr: scheme_err)
      assert_includes scheme_err.string, "unsupported source scheme"
    end
  end
end
