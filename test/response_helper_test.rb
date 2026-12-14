# frozen_string_literal: true

require_relative "test_helper"

class TestResponseHelper < LocalRouterTest
  PATH = "/v1/agents/sessions/sess_1/responses"
  RECEIPT = { "id" => "resp_1", "session_id" => "sess_1", "status" => "running" }.freeze

  def setup
    super
    serve_session
    @router.on(:post, PATH, status: 202, body: RECEIPT)
    @sessions = client.agent("support").sessions
  end

  def teardown
    @session&.close
    super
  end

  def open_session(**options)
    @session = @sessions.create(**options)
    @peer = @router.peer
  end

  def test_session_creation_forwards_metadata
    open_session(id: "sess_1", title: "Order 1042", custom: { ticket: "4721" }, incognito: true)
    body = @router.last(:post, "/v1/agents/sessions").json
    assert_equal "sess_1", body["id"]
    assert_equal "Order 1042", body["title"]
    assert_equal({ "ticket" => "4721" }, body["custom"])
    assert_equal true, body["incognito"]
  end

  def test_streams_across_tool_steps_without_consuming_the_session_events
    open_session
    @router.on(:post, PATH) do
      @peer.send_frame(type: "reasoning_delta", text: "checking ")
      @peer.send_frame(type: "responded", text: "Looking up your order.", pending_work: true)
      @peer.send_frame(type: "tool_started", tool: "orders")
      # Make the socket win the race against the HTTP receipt.
      @peer.send_frame(type: "heard", text: "Hello")
      @session.wait_for_participant(timeout: 2)
      [202, RECEIPT]
    end
    response = @session.responses.create("Where is my order?")
    @peer.send_frame(type: "reasoning_delta", text: "orders")
    @peer.send_frame(type: "response_delta", text: "It ")
    @peer.send_frame(type: "response_delta", text: "shipped")
    @peer.send_frame(type: "responded", text: "It shipped.")

    assert_equal ["Looking up your order.", "It ", "shipped"], response.text_stream.to_a
    final = response.wait(timeout: 1)
    assert_equal "Looking up your order.\nIt shipped.", final.text
    assert_equal "checking orders", final.reasoning
    refute final.blocked
    refute final.interrupted
    assert_same response.items, final.items
    assert_equal final.text, response.text(timeout: 0)
    kinds = %w[reasoning_delta responded tool_started heard reasoning_delta response_delta response_delta responded]
    assert_equal kinds, response.events.map(&:kind)
    assert_equal kinds, @session.events.take(kinds.size).map(&:kind)
  end

  def test_stream_yields_a_delta_before_the_reply_finishes_and_wait_can_retry
    open_session
    response = @session.responses.create("Hello")
    @peer.send_frame(type: "response_delta", text: "Draft")
    assert_equal "Draft", response.text_stream.first
    assert_raises(Timeout::Error) { response.wait(timeout: 0.01) }
    @peer.send_frame(type: "response_delta", text: "Hi", replace: true)
    @peer.send_frame(type: "response_delta", text: "!")
    @peer.send_frame(type: "responded")
    assert_equal "Hi!", response.text(timeout: 2)
  end

  def test_block_and_interruption_settle_only_their_own_handles
    open_session
    first = @session.responses.create("First")
    second = @session.responses.create("Second")
    @peer.send_frame(type: "blocked", reason: "policy")
    @peer.send_frame(type: "response_delta", text: "Part")
    @peer.send_frame(type: "interrupted")
    blocked = first.wait(timeout: 2)
    assert blocked.blocked
    refute blocked.interrupted
    interrupted = second.wait(timeout: 2)
    refute interrupted.blocked
    assert interrupted.interrupted
    assert_equal "Part", interrupted.text
    assert_equal %w[response_delta interrupted], second.events.map(&:kind)
  end

  def test_socket_close_keeps_partial_text
    open_session
    response = @session.responses.create("Hello")
    @peer.send_frame(type: "response_delta", text: "Partial")
    @peer.close
    final = response.wait(timeout: 2)
    assert final.interrupted
    assert_equal "Partial", final.text
  end

  def test_wait_keeps_the_full_answer_when_a_late_reader_has_missed_events
    open_session
    response = @session.responses.create("Count")
    4096.times { @peer.send_frame(type: "response_delta", text: "a") }
    @peer.send_frame(type: "responded")

    assert_equal "a" * 4096, response.text(timeout: 5)
    error = assert_raises(VA::Error) { response.events.to_a }
    assert_includes error.message, "buffer"
  end

  def test_socket_error_reaches_streams_and_wait_with_router_details
    open_session
    response = @session.responses.create("Hello")
    @peer.send_frame(type: "error", error: "provider timed out", code: "provider_timeout",
                     error_type: "server_error", doc_url: "https://example.org/timeout")
    error = assert_raises(VA::RouterError) { response.text_stream.to_a }
    assert_includes error.message, "provider timed out"
    assert_equal "provider_timeout", error.code
    assert_equal "server_error", error.type
    assert_equal "https://example.org/timeout", error.doc_url
    assert_raises(VA::RouterError) { response.wait(timeout: 1) }
    assert_equal "error", @session.events.first.kind
  end

  def test_a_refused_request_does_not_take_the_next_answer
    open_session
    @router.on(:post, PATH, status: 409, body: LocalRouter.failure("conflict", "busy", "busy"))
    assert_raises(VA::RouterError) { @session.responses.create("First") }
    @router.on(:post, PATH, status: 202, body: RECEIPT)
    response = @session.responses.create("Second")
    @peer.send_frame(type: "responded", text: "Hello!", interrupted: true)
    assert_equal "Hello!", response.text(timeout: 2)
    assert response.wait.interrupted
  end

  def test_http_only_handle_requires_a_live_session_for_all_helpers
    response = @sessions.responses("sess_1").create("Hi")
    assert_raises(VA::ConfigurationError) { response.wait }
    assert_raises(VA::ConfigurationError) { response.text }
    assert_raises(VA::ConfigurationError) { response.text_stream.to_a }
    assert_raises(VA::ConfigurationError) { response.events.to_a }
  end
end
