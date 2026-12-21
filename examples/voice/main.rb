# frozen_string_literal: true

# A voice agent that talks with you on a Stream call in your browser.
#
# Jean joins a new call. The script prints a link to the call. Open the link. Then talk to
# Jean. Ask about the weather to see Jean use get_weather.
#
# Stream runs speech-to-text, the LLM and text-to-speech. Only the tool runs in this
# process. The script prints the conversation to stdout.
#
#   export STREAM_API_KEY=... STREAM_API_SECRET=...
#   bundle exec ruby examples/voice/main.rb
#
# You can run the script from any directory. When the script runs agent.sync, the SDK reads
# the agent from agents/jean, next to this script. Set EXAMPLE_BASE_URL to open the link on a
# different deployment of the demo page.

require "getstream/agents"

# Stream runs the speech-to-text model, the LLM and the text-to-speech model. When Jean joins
# the call, Jean says the greeting exactly as it is written here. The LLM does not change the
# greeting.
agent = GetStream::Agents::Agent.new(
  folder: File.expand_path("agents/jean", __dir__),
  instructions: "You are Jean, a voice assistant. Be brief and warm. Reply in one or two sentences.",
  pipeline: {
    stt: "deepgram/flux-general-en",
    tts: "cartesia/sonic-preview",
    llm: "gemini/gemini-3.8-flash",
    greeting: "Hey, I'm Jean. What can I do for you?"
  }
)

# Register get_weather so that the LLM can use it. The tool runs in this process. Stream
# accepts only a tool that is in a tool group. In agent.yaml, the tool group weather contains
# get_weather.
agent.tools.register("get_weather", description: "Return the current weather for a location",
                     params: { location: "The city and state, for example Boulder, CO." }) do |location:|
  "It is 20 degrees and sunny in #{location}."
end

# Upload agents/jean to Stream. Jean then uses the tool group and the subagent from
# agents/jean on this call. If the files are the same as they were at the last sync, the SDK
# does not upload them again.
agent.sync

puts "Jean joins a new Stream call."
# Start a voice session. Each session has its own new call. Jean joins that call. With
# participant_wait_timeout: 0, the script prints the link immediately and does not wait for
# a caller to join. At the end of the block, the script waits until the call ends.
agent.join(participant_wait_timeout: 0) do |session|
  # The link contains a user token. Do not write the link to logs.
  puts
  puts "  Open this link to talk to Jean:"
  puts "  #{agent.monitor_url}"
  puts

  # Print a line when a caller joins the call, when the caller speaks, and when Jean replies.
  # Print each error to stderr.
  session.events.each do |event|
    case event.kind
    when "participant_joined"
      participant = event.participant
      puts "#{participant.name.empty? ? participant.user_id : participant.name} is on the call"
    when "heard"
      puts "caller: #{event.text}"
    when "responded"
      puts "jean:   #{event.text}" unless event.text.empty?
    when "error"
      warn "error: #{event.error}"
    end
  end
end
puts "The call ended."
