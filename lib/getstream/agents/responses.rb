# frozen_string_literal: true

require "securerandom"
require "timeout"

module GetStream
  module Agents
    # The things one or more turns were made of, in the order they happened.
    #
    # Read rather than watched: this is what the backend wrote down, so it reads the same
    # whether the conversation is still going or ended last week. Deltas are not here; a
    # caller who wants to watch words arrive reads Session#events.
    class Items
      include Enumerable

      # How many are read per request, and as many as the router hands over at once.
      PAGE = 200
      CEILING = 1000

      def initialize(client, session_id, response_id = nil)
        @client = client
        @session_id = session_id
        # nil for every turn in the session, set for one turn's own items.
        @response_id = response_id
      end

      # Yields every item, oldest first, fetching a page at a time.
      def each(page: PAGE, &block)
        return enum_for(:each, page: page) unless block

        size = [page, CEILING].min
        cursor = nil
        loop do
          read = list(limit: size, cursor: cursor)
          read["items"].each(&block)
          cursor = read["next_cursor"]
          break unless read["has_more"] && cursor
        end
      end

      # One page, for a caller doing its own paging. A nil cursor is the first page, and the
      # page's next_cursor the next.
      #
      # @return [Hash] the AgentResponseItemPage: items, has_more and next_cursor.
      def list(limit: nil, cursor: nil)
        @client.get("/v1/agents/sessions/{id}/responses/items",
                    path: { id: @session_id },
                    query: { response_id: @response_id, limit: limit, cursor: cursor })
      end

      def all
        to_a
      end
    end

    FinalResponse = Data.define(:text, :reasoning, :blocked, :interrupted, :items)

    # One turn, and a way to wait for or stream the answer.
    #
    # Responses#create returns as soon as the agent has started answering rather than when it
    # has finished, so this is a handle on an answer in progress.
    class AgentResponse
      attr_reader :created, :items

      def initialize(client, created, watcher: nil)
        @created = created
        @items = Items.new(client, created["session_id"], created["id"])
        @watcher = watcher
      end

      # The backend's id for this turn, empty for a session that records nothing. Not the
      # turn_id socket events carry.
      def id
        @created["id"].to_s
      end

      def status
        @created["status"].to_s
      end

      # Returns the settled reply, including after streaming. A timeout in seconds raises
      # Timeout::Error without abandoning the turn.
      def wait(timeout: nil)
        watcher.wait(@items, timeout)
      end

      def text(timeout: nil)
        wait(timeout: timeout).text
      end

      # Yields this turn's events, independent of Session#events.
      def events(&block)
        return enum_for(:events) unless block

        watcher.each_event(&block)
      end

      # Yields deltas as they arrive, or the answered text once for a step without deltas.
      def text_stream
        return enum_for(:text_stream) unless block_given?

        streamed = false
        events do |event|
          if event.kind == "response_delta" && !event.text.empty?
            streamed = true
            yield event.text
          elsif event.kind == "responded"
            yield event.text unless streamed || event.text.empty?
            streamed = false
          end
        end
      end

      private

      def watcher
        return @watcher if @watcher

        raise ConfigurationError, "open or resume a live session to wait for or stream a response, " \
                                  "or read response.items instead"
      end
    end

    # The session pushes events and closes the watcher under its lock. Readers hold that
    # lock only to pick up an event or the result, never while yielding to the caller.
    # @api private
    class TurnWatcher
      EVENT_BUFFER = 4096

      def initialize(lock)
        @lock = lock
        @changed = ConditionVariable.new
        @events = []
        @offset = 0
        @text = +""
        @part = +""
        @reasoning = +""
        @done = false
      end

      def wait(items, timeout)
        deadline = timeout && (Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout)
        @lock.synchronize do
          until @done
            remaining = deadline && (deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC))
            raise Timeout::Error, "timed out waiting for response" if remaining && remaining <= 0

            @changed.wait(@lock, remaining)
          end
          raise @error if @error

          @final ||= FinalResponse.new(@text.freeze, @reasoning.freeze, @blocked, @interrupted, items)
        end
      end

      def each_event
        cursor = 0
        loop do
          event = @lock.synchronize do
            @changed.wait(@lock) while cursor == @offset + @events.size && !@done
            raise Error, "response event buffer exceeded; read response.wait instead" if cursor < @offset
            @events[cursor - @offset]
          end
          return unless event
          raise @error if event.kind == "error"

          cursor += 1
          yield event
        end
      end

      # Returns true when the next event belongs to the next answer.
      def push(event)
        if @events.size == EVENT_BUFFER
          @events.shift
          @offset += 1
        end
        @events << event
        case event.kind
        when "response_delta"
          @part.clear if event.frame["replace"] == true
          @part << event.text
        when "reasoning_delta"
          @reasoning << event.text
        when "responded"
          @part.replace(event.text) unless event.text.empty?
          event.pending_work ? complete_step : finish(interrupted: event.interrupted)
        when "blocked" then finish(blocked: true)
        when "interrupted" then finish(interrupted: true)
        when "error"
          message = event.error.empty? ? "the router reported an error" : event.error
          @error = RouterError.new(0, "session events", message, type: event.frame["error_type"],
                                   code: event.frame["code"], doc_url: event.frame["doc_url"])
          finish
        end
        @changed.broadcast
        @done
      end

      def close
        finish(interrupted: true)
        @changed.broadcast
      end

      private

      def complete_step
        return if @part.empty?

        @text << "\n" unless @text.empty?
        @text << @part
        @part.clear
      end

      def finish(blocked: false, interrupted: false)
        complete_step
        @blocked = blocked
        @interrupted = interrupted
        @done = true
      end
    end

    # A session's turns.
    class Responses
      attr_reader :items

      def initialize(client, session_id, watch: nil)
        @client = client
        @session_id = session_id
        @watch = watch
        @items = Items.new(client, session_id)
      end

      # Asks the agent something and names the turn it answers as.
      #
      # @param images [Array<Hash>] ImageSource hashes, each a url and an optional detail.
      def create(text, images: nil)
        answer(text, nil, images: images)
      end

      # Dispatch#answer's way in.
      #
      # @api private
      # @param request_id [String] the request id of the inbound message being answered, kept
      #   with its images. Empty generates one for a question of text alone; one with images
      #   goes without.
      def answer(text, request_id, images: nil)
        # Only a question of text alone is given an id of its own; one with images goes without.
        request_id = images.to_a.any? ? nil : SecureRandom.hex(16) if request_id.to_s.empty?
        post = lambda do |watcher = nil|
          created = @client.post("/v1/agents/sessions/{id}/responses",
                                 path: { id: @session_id },
                                 body: { text: text, images: images, request_id: request_id })
          AgentResponse.new(@client, created, watcher: watcher)
        end
        @watch ? @watch.call(&post) : post.call
      end

      # A page of the turns so far, oldest first. A nil cursor is the first page, and the
      # page's next_cursor the next.
      #
      # @return [Hash] the AgentResponsePage: items, has_more and next_cursor.
      def list(limit: nil, cursor: nil)
        @client.get("/v1/agents/sessions/{id}/responses",
                    path: { id: @session_id }, query: { limit: limit, cursor: cursor })
      end

      # Goes back to a response and carries on from there.
      #
      # The reply being spoken is abandoned and later turns are no longer listed. The response
      # itself is kept. A conversation kept in Stream Chat is rewound there too: the later
      # turns are hidden in the channel and kept as a branch that can be brought back.
      #
      # @param to [AgentResponse, Hash, String] the response, a response row, any item of it,
      #   or its id.
      def rewind(to)
        response_id = Responses.id_of(to)
        if response_id.empty?
          raise ConfigurationError,
                "that response has no id, which is what a session that records nothing hands back; " \
                "there is nothing to rewind to"
        end

        @client.post("/v1/agents/sessions/{id}/rewind",
                     path: { id: @session_id }, body: { response_id: response_id })
      end

      def self.id_of(response)
        case response
        when AgentResponse then response.id
        when Hash then (response["response_id"] || response["id"]).to_s
        else response.to_s
        end
      end
    end
  end
end
