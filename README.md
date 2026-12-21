# Stream Agents Ruby SDK

<p align="center">
  <a href="https://github.com/GetStream/stream-agents-ruby/actions/workflows/ci.yml"><img src="https://github.com/GetStream/stream-agents-ruby/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://rubygems.org/gems/stream-agents"><img src="https://img.shields.io/gem/v/stream-agents" alt="Gem Version" /></a>
  <a href="https://www.ruby-lang.org/en/"><img src="https://img.shields.io/badge/Ruby-3.3%2B-CC342D" alt="Ruby 3.3+" /></a>
</p>

The Ruby SDK for [Stream Agents](https://github.com/GetStream/Agents), an open source framework
for text and voice agents.

* **Build quickly.** Build agents for support, legal, healthcare and other domains. Give your
  coding agent the Stream skills from [getstream.io/SKILL.md](https://getstream.io/SKILL.md).
* **Sovereign AI.** You are not locked in to one model, database or memory provider. Change
  to a better model when it is released, to a cheaper open model, or to your own model.
* **Performance and edge.** The backend is written in Go. The hosted version runs on an edge
  network around the world and uses WARP for fast audio.

## Quick Links

- [Quickstart](https://getstream.io/agents/docs/quickstart/?server=ruby): build an agent and
  connect an app to it
- [Documentation](https://getstream.io/agents/docs/?server=ruby): agents, sessions, tools,
  connectors and auth
- [Tool calling and dispatch](https://getstream.io/agents/docs/tool-calling-and-dispatch/?server=ruby)
- [Examples](https://github.com/GetStream/stream-agents-ruby#more-examples)
- [Ruby SDK guide](https://getstream.io/agents/docs/ruby/?server=ruby)
- [getstream.io/SKILL.md](https://getstream.io/SKILL.md): skills that teach Claude Code, Cursor
  or Codex to build with Stream
- [MCP server](https://getstream.io/cli/docs/mcp/): gives your coding agent access to your Stream
  apps

## Installation

```bash
bundle add stream-agents
```

## Requirements

- Ruby 3.3 or later
- The API key and secret of a Stream app

## Quickstart

### 1. Set the credentials

Export the API key and secret of your Stream app:

```bash
export STREAM_API_KEY=your_api_key
export STREAM_API_SECRET=your_api_secret
```

### 2. Create an agent and open a session

Create the directory `agents/myagent` with an `agent.yaml` file:

```yaml
name: myagent
description: A support agent that answers questions about orders.
```

Put the system prompt in `agents/myagent/instructions.md`. Then create the agent, sync it and open
a session:

```ruby
require "getstream/agents"

agent = GetStream::Agents::Agent.new(folder: "agents/myagent")
agent.sync

session = agent.sessions.create
```

`Agent.new` loads the agent from the directory. `sync` uploads that directory to Stream, and new
sessions use it.

### 3. Send a message

Ask the agent a question and print the reply as it arrives:

```ruby
response = session.responses.create("Where is order 1042?")
response.text_stream { |chunk| print chunk }
puts

session.close
```

### 4. Add a tool

A tool is a Ruby block that you register on `agent.tools`. The `params:` hash describes the
tool's arguments: each key is an argument, and each value tells the model what the argument is
for. Each argument is a required string. For other types, give a JSON Schema in `parameters:`.
The block gets the arguments as keywords.

```ruby
# Register the tool after Agent.new and before agent.sessions.create from step 2.
agent.tools.register("lookup_order", description: "Look up an order by its number",
                     params: { order_id: "the order number, e.g. 1042" }) do |order_id:|
  "Order #{order_id} shipped yesterday."
end
```

Then add the tool to a tool group in `agent.yaml`:

```yaml
tools:
  - name: orders
    tools: [lookup_order]
```

When the model calls `lookup_order`, the SDK runs the block and sends the result back to the
model: a string as it is, any other value as JSON. The block runs in your service, so a tool can
read your database or call your internal APIs. If no tool group contains the tool,
`agent.sessions.create` fails with 400 `tool_not_configured` and raises
`GetStream::Agents::RouterError`. See
[Tool calling and dispatch](https://getstream.io/agents/docs/tool-calling-and-dispatch/?server=ruby).

### 5. Call the agent

`join` starts a voice session, and the agent joins a Stream call. Open the link from
`monitor_url` in a browser to talk to the agent:

```ruby
agent.join(participant_wait_timeout: 0) do
  puts agent.monitor_url
end
```

`participant_wait_timeout: 0` prints the link at once. Without it, `join` first waits up to 10
seconds for a person to join the call. After the block, `join` waits until the session ends and
then closes it.

### 6. Create a user token

Client SDKs connect to Stream as a user, with a user token. Create the token on your backend: the
app's secret signs it, and the secret must not reach the device.

```ruby
api = GetStream::Agents::Client.new
token = api.create_user_token("user-42")
puts token
```

## More Examples

- [text](https://github.com/GetStream/stream-agents-ruby/tree/main/examples/text): a text
  agent that replies to your questions in the terminal.
- [voice](https://github.com/GetStream/stream-agents-ruby/tree/main/examples/voice): a voice
  agent that talks with you on a Stream call in your browser.

## What else is in the box

- **Agents as code.** Keep the agent's config, instructions, skills, knowledge and simulations in
  a directory next to your code. Review changes in pull requests, and ship them with `sync`. See
  [Creating an agent](https://getstream.io/agents/docs/creating-an-agent/?server=ruby).
- **Dispatch workers.** Answer the chats and phone calls that users start, from a worker on your
  own servers. The worker connects out to Stream, so you open no ports. See
  [Tool calling and dispatch](https://getstream.io/agents/docs/tool-calling-and-dispatch/?server=ruby).
- **Conversation history.** Users come back to their conversations: list, search and resume
  them. Fork a conversation to try it again with a different model or agent. See
  [Session history and forking](https://getstream.io/agents/docs/session-history-and-forking/?server=ruby).
- **Telephony.** Let the agent answer phone calls and call people. See
  [Telephony](https://getstream.io/agents/docs/telephony/?server=ruby).
- **Model routing.** One API for LLMs, speech to text, text to speech and speech to speech. A
  route tries its preferred model first and fails over to the next one when it is down. Change
  the model in the config, not in the code. See
  [Routers](https://getstream.io/agents/docs/router-intro/?server=ruby).
- **Spend limits.** Cap what the organization, an app, an API key, a user or a team can spend in
  a day, a week or a month. See
  [Spend limits](https://getstream.io/agents/docs/spend-limits/?server=ruby).
- **Per-user connections.** Let each user connect their own Linear or Google account from your
  app: your backend starts the OAuth sign-in, and the agent then acts as that user. Connect the
  company's account once for all users. See
  [User connection](https://getstream.io/agents/docs/connectors/user-connection/?server=ruby).

## Development

See [AGENTS.md](https://github.com/GetStream/stream-agents-ruby/blob/main/AGENTS.md) for the
build, the tests, the spec update and the release.

## License

Apache 2.0. See [LICENSE](LICENSE).
