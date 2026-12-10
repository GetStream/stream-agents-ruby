# AGENTS.md

The Ruby SDK for Stream's agents backend, gem `getstream-vision-agents`, module
`GetStream::VisionAgents`. The router and its API live in
[GetStream/Agents](https://github.com/GetStream/Agents).

Before you change the SDK, read the `sdk-ruby` skill (`.claude/skills/sdk-ruby/SKILL.md`): the
generated spec table, sockets, dispatch, folder sync, tests and publishing.

## Ruby

Nothing is installed on the host. Every command runs in Docker, from the repository root:

```bash
docker run --rm -v "$PWD:/repo" -v va-ruby-bundle:/usr/local/bundle -w /repo ruby:4.0 \
  sh -c "bundle install && bundle exec rake"
docker run --rm -v "$PWD:/repo" -v va-ruby-bundle:/usr/local/bundle -w /repo ruby:4.0 \
  sh -c "bundle install && ruby script/generate"   # after a new api/openapi.yaml
```

## The spec

`api/openapi.yaml` is a copy of `acceleration/api/openapi.yaml` in GetStream/Agents. Never edit
it by hand, and never edit `lib/getstream/vision_agents/generated/spec.rb`. Copy the router's
file, regenerate, and commit both.

## Testing

- Never mock. The unit tests run against a real HTTP and websocket server on a local port (see
  the `sdk-ruby` skill).
- Test behavior, not calling a path. Assert on outputs and state.
- Every new test catches a defect you can name. If a plausible broken implementation still
  passes, fix the test or drop it.
- A regression test fails before the fix; if you could not check that, say why.
- Never weaken or delete a meaningful test to get green.
- Wait for async state with a deadline, not a sleep.

## Code style

- Smallest possible diff. Prefer deleting code over adding it.
- Match the style and abstraction level of surrounding code.
- Fix root causes, not symptoms.
- Background work, queues, retries and caches need an owner, a bound and a shutdown.
- Never invent results or say a check passed that you did not run.
