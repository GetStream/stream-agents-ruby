# frozen_string_literal: true

# A text agent that replies to your questions in the terminal.
#
# Type a question. Then press Enter. Jean replies in text. When you ask about the weather,
# Jean uses get_weather. Press Ctrl-D to quit.
#
#   export STREAM_API_KEY=... STREAM_API_SECRET=...
#   bundle exec ruby examples/text/main.rb
#
# You can run the script from any directory. When the script runs agent.sync, the SDK reads
# the agent from agents/jean, next to this script.

require "getstream/agents"

# Yield each line you type, until you press Ctrl-D. Blank lines are skipped.
def read_questions
  $stdin.each_line do |line|
    question = line.strip
    yield question unless question.empty?
  end
end

# Send the question to the agent. Then print each part of the reply when it arrives.
def ask(session, question)
  session.responses.create(question).events do |event|
    case event.kind
    when "response_delta" then print event.text
    when "responded" then puts unless event.pending_work && event.text.empty?
    end
  end
rescue GetStream::Agents::RouterError => e
  warn "error: #{e.message}"
end

$stdout.sync = true

# Jean runs on Stream. To select the LLM for this conversation, set the llm key of pipeline.
# Stream adds the label customer_id=123 to the cost of each request. Jean recalls only the
# memories of the user 123.
agent = GetStream::Agents::Agent.new(
  folder: File.expand_path("agents/jean", __dir__),
  instructions: "You are Jean, a friendly assistant. Write replies of one or two sentences.",
  pipeline: { llm: "llm-fast" },
  cost_tracking: { customer_id: "123" },
  memory_filter: { user_id: "123" }
)

# Register get_weather so that the LLM can use it. The tool runs in this process. Stream
# accepts only a tool that is in a tool group. In agent.yaml, the tool group weather contains
# get_weather.
agent.tools.register("get_weather", description: "Return the current weather for a location",
                     params: { location: "The city and state, for example Boulder, CO." }) do |location:|
  "It is 20 degrees and sunny in #{location}."
end

# Upload agents/jean to Stream. Jean then uses the tool group from agents/jean in this
# conversation. If the files are the same as they were at the last sync, the SDK does not
# upload them again.
agent.sync

# Start a text conversation. Jean does not join a call. The conversation ends at the end of
# the block.
agent.chat do |session|
  puts "Ask Jean something. Press Ctrl-D to quit."
  read_questions { |question| ask(session, question) }
end
