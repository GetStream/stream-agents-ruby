# frozen_string_literal: true

require_relative "test_helper"

class TestFolder < Minitest::Test
  def setup
    @root = File.join(Dir.mktmpdir, "jean")
  end

  def teardown
    FileUtils.rm_rf(File.dirname(@root))
  end

  def write(name, content)
    path = File.join(@root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  def test_a_directory_is_read_as_instructions_skills_and_knowledge
    write("agent.yaml", "name: jean\n")
    write("instructions.md", "You are Jean.\n")
    write("skills/think.md", "---\ndescription: Work something out before answering\ndeadline: 30s\n---\n" \
                             "Take your time and reason it through.\n")
    write("knowledge/pricing.md", "# Pricing\n\nA call costs a penny.\n")

    folder = VA::Folder.load(@root)

    assert_equal "jean", folder.name
    assert_equal "You are Jean.", folder.instructions
    assert_equal [VA::Skill.new(name: "think", description: "Work something out before answering",
                                instructions: "Take your time and reason it through.", deadline: 30.0)],
                 folder.skills
    assert_equal ["pricing.md"], folder.knowledge.map(&:source)
  end

  def test_the_fingerprint_is_the_one_every_sdk_takes
    write("agent.yaml", "name: jean\nllm: openai/gpt-5.6\n")
    write("instructions.md", "You are Jean.\n")
    write("skills/think.md", "---\ndescription: Work it out\ndeadline: 30s\n---\nReason it through.\n")
    write("knowledge/pricing.md", "# Pricing\n\nA penny.\n")

    folder = VA::Folder.load(@root)
    assert_equal "02a7b2c8428f31e3a2b93ca2f5a6ec70", folder.fingerprint

    write("knowledge/urls.yaml", "- https://example.com/plans\n")
    refute_equal folder.fingerprint, VA::Folder.load(@root).fingerprint
  end

  def test_skill_folders_fingerprint_the_way_go_does
    write("agent.yaml", "name: jean\nllm: openai/gpt-5.6\nsandbox: daytona\n")
    write("instructions.md", "You are Jean.\n")
    write("skills/think.md", "---\ndescription: Work it out\ndeadline: 30s\n---\nReason it through.\n")
    write("skills/pdf/SKILL.md", "---\ndescription: Fill PDF forms\ndeadline: 2m\n---\nFill the form.\n")
    write("skills/pdf/reference/forms.md", "# Forms\n")
    write("skills/pdf/scripts/fill.py", "print('filled')\n")
    write("skills/pdf/scripts/lib/fill_lib.py", "def fill():\n    return 1\n")
    write("skills/pdf/scripts/__pycache__/fill.cpython-313.pyc", "\xcb\x0d\xff".b)
    write("skills/pdf/.DS_Store", "\x00\xff".b)
    write("knowledge/pricing.md", "# Pricing\n\nA penny.\n")

    assert_equal "e47f7807b97bbcbdee683c6c481d1d36", VA::Folder.load(@root).fingerprint
  end

  def test_a_skill_folder_brings_its_nested_text_files_and_leaves_hidden_ones
    write("agent.yaml", "name: jean\n")
    write("skills/pdf/SKILL.md", "---\ndescription: Fill PDF forms\n---\nFill the form.\n")
    write("skills/pdf/reference/forms.md", "# Forms\n")
    write("skills/pdf/scripts/lib/fill.py", "print('filled')\n")
    write("skills/pdf/scripts/__pycache__/fill.py", "cached\n")
    write("skills/pdf/.hidden/notes.md", "hidden\n")
    write("skills/pdf/.DS_Store", "\x00\xff".b)

    skill = VA::Folder.load(@root).skills[0]

    assert_equal "pdf", skill.name
    assert_equal "Fill the form.", skill.instructions
    assert_equal({ "reference/forms.md" => "# Forms\n", "scripts/lib/fill.py" => "print('filled')\n" }, skill.files)
    assert_equal({ "reference/forms.md" => "# Forms\n", "scripts/lib/fill.py" => "print('filled')\n" },
                 skill.request[:files])
  end

  def test_moving_a_skill_into_a_folder_keeps_its_fingerprint_until_it_brings_a_file
    write("agent.yaml", "name: jean\n")
    write("skills/pdf.md", "---\ndescription: Fill PDF forms\n---\nFill the form.\n")
    single = VA::Folder.load(@root).fingerprint

    FileUtils.mkdir_p(File.join(@root, "skills/pdf"))
    FileUtils.mv(File.join(@root, "skills/pdf.md"), File.join(@root, "skills/pdf/SKILL.md"))
    assert_equal single, VA::Folder.load(@root).fingerprint
    refute VA::Folder.load(@root).skills[0].request.key?(:files)

    write("skills/pdf/forms.md", "# Forms\n")
    refute_equal single, VA::Folder.load(@root).fingerprint
  end

  def test_a_skill_folder_that_is_not_a_skill_is_refused
    write("agent.yaml", "name: jean\n")
    write("skills/pdf/forms.md", "# Forms\n")
    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
    assert_includes error.message, "has no SKILL.md, so it is not a skill"

    write("skills/pdf/SKILL.md", "---\ndescription: Fill PDF forms\n---\nFill the form.\n")
    write("skills/pdf.md", "---\ndescription: Fill PDF forms\n---\nFill the form.\n")
    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
    assert_equal 'skill "pdf" is both pdf and pdf.md', error.message

    FileUtils.rm(File.join(@root, "skills/pdf.md"))
    write("skills/pdf/logo.png", "\x89PNG\xff".b)
    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
    assert_includes error.message, "logo.png is not text, and a skill brings only text files"
  end

  def test_refresh_hours_and_simulations_fingerprint_the_way_go_does
    write("agent.yaml", "name: jean\nllm: openai/gpt-5.6\n")
    write("instructions.md", "You are Jean.\n")
    write("knowledge/urls.yaml", "- https://example.com/pricing\n- url: https://example.com/plans\n  title: Plans\n" \
                                 "  refresh_hours: 24\n")
    write("simulations/b.yaml", "- name: lunch <order> & \"change\"\n  scenario: \"Order a club,\\n\\tthen swap it\"\n" \
                                "  assertion: One veggie wrap.\n  mode: audio\n  variations: 3\n  tags:\n" \
                                "    team: voice\n    a: b\n- name: dinner\n  scenario: Book a table\n" \
                                "  assertion: Booked\n")
    write("simulations/a.yml", "- name: breakfast\n  scenario: Eggs\n  assertion: Eggs\n  max_turns: 4\n  tags: {}\n")
    write("simulations/notes.txt", "not a simulation")

    folder = VA::Folder.load(@root)

    assert_equal 24, folder.knowledge_urls[1].refresh_hours
    assert_equal ["breakfast", 'lunch <order> & "change"', "dinner"], folder.simulations.map(&:name)
    assert_equal "229a3c5c66835374f8aee179a67eedf2", folder.fingerprint
  end

  def test_a_refresh_that_is_not_a_whole_number_of_hours_is_refused
    write("agent.yaml", "name: jean\n")
    ["0", "1.5", "daily"].each do |hours|
      write("knowledge/urls.yaml", "- url: https://example.com/plans\n  refresh_hours: #{hours}\n")

      assert_raises(VA::ConfigurationError, hours) { VA::Folder.load(@root) }
    end
  end

  def test_an_empty_simulations_directory_is_not_the_same_as_none
    write("agent.yaml", "name: jean\n")
    without = VA::Folder.load(@root)
    FileUtils.mkdir_p(File.join(@root, "simulations"))
    empty = VA::Folder.load(@root)

    assert_nil without.simulations
    assert_equal [], empty.simulations
    refute_equal without.fingerprint, empty.fingerprint
  end

  def test_a_simulation_that_cannot_be_run_is_refused
    write("agent.yaml", "name: jean\n")
    ["- name: a\n  scenario: s\n", "- name: a\n  scenario: s\n  assertion: x\n  judge: llm\n",
     "- name: a\n  scenario: s\n  assertion: x\n  mode: video\n", "- name: a\n  scenario: s\n  assertion: x\n  variations: many\n",
     "name: a\n"].each do |yaml|
      write("simulations/one.yaml", yaml)

      assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }
    end
  end

  def test_a_simulation_name_two_files_share_is_refused
    write("agent.yaml", "name: jean\n")
    write("simulations/a.yaml", "- name: lunch\n  scenario: s\n  assertion: x\n")
    write("simulations/b.yaml", "- name: lunch\n  scenario: t\n  assertion: y\n")

    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
    assert_includes error.message, "a.yaml"
  end

  def test_nested_knowledge_keeps_its_path_and_skips_what_is_not_a_document
    write("agent.yaml", "name: jean\n")
    write("knowledge/reference/api.md", "# API\n\nthe endpoints\n")
    write("knowledge/logo.png", "not a document")
    write("knowledge/empty.md", "   \n")

    assert_equal ["reference/api.md"], VA::Folder.load(@root).knowledge.map(&:source)
  end

  def test_declared_pages_are_read_without_being_ingested
    write("agent.yaml", "name: jean\n")
    write("knowledge/pricing.md", "# Pricing\n\nA call costs a penny.\n")
    write("knowledge/urls.yaml", "- https://example.com/pricing\n- url: https://example.com/plans\n  title: Plans\n" \
                                 "  description: What each plan includes.\n")
    write("knowledge/reference/urls.yaml", "the urls we used to have\n")

    folder = VA::Folder.load(@root)

    assert_equal ["pricing.md", "reference/urls.yaml"], folder.knowledge.map(&:source)
    assert_equal [VA::KnowledgeURL.new(url: "https://example.com/pricing"),
                  VA::KnowledgeURL.new(url: "https://example.com/plans", title: "Plans",
                                       description: "What each plan includes.")], folder.knowledge_urls
  end

  def test_a_page_that_cannot_be_fetched_or_described_is_refused
    ["- example.com/pricing\n", "- url: https://example.com/plans\n  heading: Plans\n",
     "- [https://example.com/plans]\n"].each do |declaration|
      write("agent.yaml", "name: jean\n")
      write("knowledge/urls.yaml", declaration)

      assert_raises(VA::ConfigurationError, declaration) { VA::Folder.load(@root) }
    end
  end

  def test_a_skill_needs_a_description_and_can_be_renamed
    write("agent.yaml", "name: jean\n")
    write("skills/01-think.md", "---\nname: think\ndescription: Work something out\n---\nReason it through.\n")
    assert_equal "think", VA::Folder.load(@root).skills[0].name

    write("skills/think.md", "Just a body, with nothing saying when to use it.\n")
    assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
  end

  def test_the_declaration_says_what_the_agent_is_called_and_runs_on
    write("agent.yaml", "name: receptionist\nllm: openai/gpt-5.6\nsts: \"\"\nkeyterms: [Stream Agents]\n" \
                        "video:\n  source: camera\ngreeting:\n  text: Hello\n  mode: exact\nharness: default\n")

    folder = VA::Folder.load(@root)

    assert_equal "receptionist", folder.name
    assert_equal "openai/gpt-5.6", folder.settings["llm"]
    assert_equal({ "text" => "Hello", "mode" => "exact" }, folder.settings["greeting"])
    assert_equal "default", folder.settings["harness"]
    assert_equal ["Stream Agents"], folder.settings["keyterms"]
    assert_equal "", folder.settings["sts"]
    assert_equal({ "source" => "camera", "max_frames" => 1 }, folder.settings["video"])
  end

  def test_a_declaration_key_nobody_knows_is_refused
    ["name: jean\nlmm: openai/gpt-5.6\n", "video:\n  max_frames: 9\n", "keyterms: Stream Agents\n",
     "dispatch:\n  sms: enabled\n", "speed: 1.1\n", "thinking_llm: llm-thinking\n", "agent_plugins: [linear]\n",
     "user_plugins: [linear]\n", "plugin_events: [linear]\n", "progressive_tools: true\n",
     "greeting:\n  text: Hello\n  tone: warm\n", "sandbox_options:\n  memory: 4\n",
     "sandbox_options:\n  timeout: 2h\n", "sandbox_options:\n  cpu: two\n",
     "sandbox_options:\n  network: maybe\n", "end_of_turn:\n  max_wait_ms: 900\n",
     "end_of_turn: {}\n"].each do |yaml|
      write("agent.yaml", yaml)

      assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }
    end
  end

  def test_a_greeting_as_text_has_mode_variation
    write("agent.yaml", "name: jean\ngreeting: Hello\n")

    assert_equal({ "text" => "Hello", "mode" => "variation" }, VA::Folder.load(@root).settings["greeting"])
  end

  def test_an_empty_greeting_has_empty_text
    write("agent.yaml", "name: jean\ngreeting: \"\"\n")

    assert_equal({ "text" => "", "mode" => "variation" }, VA::Folder.load(@root).settings["greeting"])
  end

  def test_a_greeting_without_mode_has_mode_variation
    ["greeting:\n  text: Hello\n", "greeting:\n  text: Hello\n  mode: \"\"\n"].each do |yaml|
      write("agent.yaml", "name: jean\n#{yaml}")

      assert_equal({ "text" => "Hello", "mode" => "variation" }, VA::Folder.load(@root).settings["greeting"], yaml)
    end
  end

  def test_a_greeting_with_no_value_is_nil
    write("agent.yaml", "name: jean\ngreeting:\n")

    assert_nil VA::Folder.load(@root).settings["greeting"]
  end

  def test_a_greeting_that_is_not_text_or_a_mapping_is_refused
    write("agent.yaml", "name: jean\ngreeting: [Hello]\n")

    refusal = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
    assert_includes refusal.message, "greeting must be a string, or a mapping with the keys \"text\" and \"mode\""
  end

  def test_connectors_are_read_as_written
    write("agent.yaml", "name: jean\nconnectors:\n  - linear\n  - name: issues\n    connector: linear\n" \
                        "    tools: [list_*]\n    connection: prod\n    required: true\n")

    folder = VA::Folder.load(@root)

    assert_equal [{ "name" => "linear", "connector" => "", "tools" => nil, "connection" => nil, "required" => nil },
                  { "name" => "issues", "connector" => "linear", "tools" => ["list_*"], "connection" => "prod",
                    "required" => true }], folder.settings["connectors"]
  end

  # Every SDK refuses these rows with the same reasons.
  def test_a_tool_group_the_file_cannot_read_is_refused_with_its_reason
    {
      "tools:\n  progressive: true\n" =>
        "tools is a list of groups, each with a name and its tools, such as - {name: booking, loading: full, tools: [lookup_booking]}; progressive: true is now loading: summary, and output_retention moves onto each group",
      "tools: {}\n" =>
        "tools is a list of groups, each with a name and its tools, such as - {name: booking, loading: full, tools: [lookup_booking]}; progressive: true is now loading: summary, and output_retention moves onto each group",
      "tools: lookup_order\n" =>
        "tools must be a list of groups",
      "tools:\n  - lookup_order\n" =>
        "a tool group is a mapping with a name and its tools",
      "tools:\n  - ~\n" =>
        "a tool group is a mapping with a name and its tools",
      "tools:\n  - name: orders\n    tools: [a]\n    foo: 1\n" =>
        "unknown tool group setting: foo",
      "tools:\n  - &g {name: orders, tools: [a]}\n  - <<: *g\n    name: billing\n" =>
        "unknown tool group setting: <<",
      "tools:\n  - tools: [a]\n" =>
        "a tool group needs a name",
      "tools:\n  - name: Orders\n    tools: [a]\n" =>
        'tool group "Orders": name is a lowercase letter, then up to 62 lowercase letters, digits, - or _',
      "tools:\n  - name: 7\n    tools: [a]\n" =>
        'tool group "7": name is a lowercase letter, then up to 62 lowercase letters, digits, - or _',
      "tools:\n  - name: {a: b}\n    tools: [a]\n" =>
        "a tool group name is a lowercase letter, then up to 62 lowercase letters, digits, - or _",
      "tools:\n  - name: orders\n" =>
        'tool group "orders" names no tools',
      "tools:\n  - name: orders\n    tools: []\n" =>
        'tool group "orders" names no tools',
      "tools:\n  - name: orders\n    tools: a\n" =>
        'tool group "orders" names no tools',
      "tools:\n  - name: orders\n    tools: [{a: b}]\n" =>
        'tool group "orders" should name its tools as text',
      "tools:\n  - name: orders\n    tools: [1]\n" =>
        'tool group "orders" should name its tools as text',
      "tools:\n  - name: orders\n    tools: [~]\n" =>
        'tool group "orders" should name its tools as text',
      "tools:\n  - name: orders\n    loading: eager\n    tools: [a]\n" =>
        'tool group "orders": loading is full, summary, deferred, not "eager"',
      "tools:\n  - name: orders\n    output_retention: 30\n    tools: [a]\n" =>
        'tool group "orders": output_retention is none, a number of hours such as 12h, or a number of days such as 30d, not "30"',
      "tools:\n  - name: orders\n    output_retention: 30m\n    tools: [a]\n" =>
        'tool group "orders": output_retention is none, a number of hours such as 12h, or a number of days such as 30d, not "30m"',
      "tools:\n  - name: orders\n    output_retention: 0h\n    tools: [a]\n" =>
        'tool group "orders": output_retention is none, a number of hours such as 12h, or a number of days such as 30d, not "0h"',
      "tools:\n  - name: orders\n    output_retention: [a]\n    tools: [a]\n" =>
        'tool group "orders": output_retention is none, a number of hours such as 12h, or a number of days such as 30d'
    }.each do |yaml, reason|
      write("agent.yaml", "name: jean\n#{yaml}")

      error = assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }

      assert error.message.end_with?("agent.yaml: #{reason}"), error.message
    end
  end

  DEFINITIONS_OF = "name: jean\ntools:\n  - name: device\n    tools: [get_location]\n    definitions:"
  ITEM = "\n      - "

  # Every SDK refuses these rows with the same reasons.
  def test_a_tool_definition_the_file_cannot_read_is_refused_with_its_reason
    {
      " get_location" => 'tool group "device": definitions must be a list, one mapping for each function',
      " {name: get_location}" => 'tool group "device": definitions must be a list, one mapping for each function',
      "#{ITEM}get_location" => 'tool group "device": a tool definition is a mapping with a name and a description',
      "#{ITEM}~" => 'tool group "device": a tool definition is a mapping with a name and a description',
      "#{ITEM}{name: get_location, summary: Where.}" => "unknown tool definition setting: summary",
      "#{ITEM}{name: get_location, zeta: 1, beta: 2}" => "unknown tool definition setting: beta",
      "#{ITEM}{description: Where.}" => 'tool group "device": a tool definition needs a name',
      "#{ITEM}{name: \"\", description: Where.}" => 'tool group "device": a tool definition needs a name',
      "#{ITEM}{name: ~, description: Where.}" => 'tool group "device": a tool definition needs a name',
      "#{ITEM}{name: [a], description: Where.}" => 'tool group "device": a tool definition needs a name',
      "#{ITEM}{name: get_location, description: [a]}" => 'tool definition "get_location": description must be text',
      "#{ITEM}{name: get_location, display_title: {a: b}}" =>
        'tool definition "get_location": display_title must be text',
      "#{ITEM}{name: get_location, parameters: object}" =>
        'tool definition "get_location": parameters must be a JSON Schema object, such as {type: object}',
      "#{ITEM}{name: get_location, parameters: [a]}" =>
        'tool definition "get_location": parameters must be a JSON Schema object, such as {type: object}',
      "#{ITEM}{name: get_location, approval: Share it}" =>
        'tool definition "get_location": approval must be a mapping with a title',
      "#{ITEM}{name: get_location, approval: {title: Share it, button: Yes}}" => "unknown approval setting: button",
      "#{ITEM}{name: get_location, approval: {title: [a]}}" =>
        'tool definition "get_location": approval title must be text',
      "#{ITEM}{name: get_location, approval: {title: Share it, message: {a: b}}}" =>
        'tool definition "get_location": approval message must be text',
      "#{ITEM}{name: get_location, approval: {title: Share it, reason_argument: [a]}}" =>
        'tool definition "get_location": approval reason_argument must be text',
      "#{ITEM}{name: get_location, approval: {title: Share it, allow_title: {a: b}}}" =>
        'tool definition "get_location": approval allow_title must be text',
      "#{ITEM}{name: get_location, approval: {title: Share it, decline_title: [a]}}" =>
        'tool definition "get_location": approval decline_title must be text'
    }.each do |definitions, reason|
      write("agent.yaml", "#{DEFINITIONS_OF}#{definitions}\n")

      error = assert_raises(VA::ConfigurationError, definitions) { VA::Folder.load(@root) }

      assert error.message.end_with?("agent.yaml: #{reason}"), error.message
    end
  end

  def test_an_empty_definitions_list_is_left_out
    [" []", " ~", "", ' ""'].each do |definitions|
      write("agent.yaml", "#{DEFINITIONS_OF}#{definitions}\n")

      assert_equal [{ "name" => "device", "tools" => ["get_location"] }], VA::Folder.load(@root).settings["tools"],
                   definitions
    end
  end

  def test_tool_definition_texts_are_read_as_written
    write("agent.yaml", "#{DEFINITIONS_OF}#{ITEM}name: get_location\n        description: Where the person is.\n" \
                        "        display_title: Checking your location\n" \
                        "        approval: {title: Share your location?, message: Only your city., " \
                        "reason_argument: purpose, allow_title: Share, decline_title: Not now}" \
                        "#{ITEM}{name: 7, description: 42}#{ITEM}{name: 1.50, description: yes, display_title: 0o17}\n")

    assert_equal [{ "name" => "get_location", "description" => "Where the person is.",
                    "display_title" => "Checking your location",
                    "approval" => { "title" => "Share your location?", "message" => "Only your city.",
                                    "reason_argument" => "purpose", "allow_title" => "Share",
                                    "decline_title" => "Not now" } },
                  { "name" => "7", "description" => "42" },
                  { "name" => "1.50", "description" => "yes", "display_title" => "0o17" }],
                 VA::Folder.load(@root).settings["tools"].first["definitions"]
  end

  def test_a_tool_definition_setting_with_no_value_is_left_out
    write("agent.yaml", "#{DEFINITIONS_OF}#{ITEM}name: get_location\n        description: \"\"\n" \
                        "        display_title: ~\n        parameters:\n        approval:\n" \
                        "#{ITEM}{name: list_events, approval: {}}" \
                        "#{ITEM}{name: lookup, parameters: \"\", approval: ''}" \
                        "#{ITEM}{name: share, approval: {title: \"\", message: ~, reason_argument: Null}}\n")

    assert_equal [{ "name" => "get_location" }, { "name" => "list_events", "approval" => {} }, { "name" => "lookup" },
                  { "name" => "share", "approval" => {} }],
                 VA::Folder.load(@root).settings["tools"].first["definitions"]
  end

  def test_tool_definitions_that_use_an_alias_load
    write("agent.yaml", "name: jean\ntools:\n  - name: device\n    tools: [get_location, list_events]\n" \
                        "    definitions:#{ITEM}name: get_location\n        description: &d Where.\n" \
                        "        parameters: &p {type: object, required: [purpose]}\n        approval: &a {title: Share?}" \
                        "#{ITEM}name: list_events\n        description: *d\n        parameters: *p\n        approval: *a\n" \
                        "  - name: phone\n    tools: [dial]\n    definitions:\n" \
                        "      - {name: dial, description: *d, parameters: *p}\n")

    tools = VA::Folder.load(@root).settings["tools"]

    assert_equal({ "name" => "list_events", "description" => "Where.",
                   "parameters" => { "type" => "object", "required" => ["purpose"] },
                   "approval" => { "title" => "Share?" } }, tools[0]["definitions"][1])
    assert_equal [{ "name" => "dial", "description" => "Where.",
                    "parameters" => { "type" => "object", "required" => ["purpose"] } }], tools[1]["definitions"]
  end

  def test_tool_definition_parameters_have_their_yaml_types
    write("agent.yaml", "#{DEFINITIONS_OF}#{ITEM}name: get_location\n        parameters:\n" \
                        "          n: ~\n          e:\n          b1: true\n          b2: FALSE\n          i: 42\n" \
                        "          neg: -3\n          o: 0o17\n          h: 0x1F\n          f: 1.5\n          x: 1e3\n" \
                        "          d: .5\n          s1: \"7\"\n          s2: !!str true\n          s3: yes\n          s4: on\n" \
                        "          s5: 0xwallet\n          s6: 1_000\n          s7: 1:20\n          s8: 2024-01-01\n" \
                        "          s9: 2001-12-14t21:59:43.10-05:00\n" \
                        "          list: [1, a, true]\n          nested: {k: v}\n          7: seven\n")

    parameters = VA::Folder.load(@root).settings["tools"].first["definitions"].first["parameters"]

    assert_equal({ "n" => nil, "e" => nil, "b1" => true, "b2" => false, "i" => 42, "neg" => -3, "o" => 15, "h" => 31,
                   "f" => 1.5, "x" => 1000.0, "d" => 0.5, "s1" => "7", "s2" => "true", "s3" => "yes", "s4" => "on",
                   "s5" => "0xwallet", "s6" => "1_000", "s7" => "1:20", "s8" => "2024-01-01",
                   "s9" => "2001-12-14t21:59:43.10-05:00", "list" => [1, "a", true], "nested" => { "k" => "v" },
                   "7" => "seven" }, parameters)
    # In Ruby, 1000.0 == 1000, so assert_equal alone does not compare the class.
    assert_equal [Integer, Integer, Integer, Float], parameters.values_at("i", "o", "h", "x").map(&:class)
  end

  def test_an_agent_yaml_with_only_comments_loads
    ["# jean, to be written\n", "---\n# jean, to be written\n", "~\n"].each do |declared|
      write("agent.yaml", declared)

      assert_equal({}, VA::Folder.load(@root).settings, declared)
    end
  end

  def test_tool_groups_are_read_and_an_empty_setting_is_left_out
    write("agent.yaml", "name: jean\ntools:\n  - name: orders\n    tools: [lookup_order]\n" \
                        "  - name: billing\n    loading: summary\n    output_retention: 30d\n    tools: [refund, invoice]\n" \
                        "  - name: notes\n    loading: ~\n    output_retention: ~\n    tools: [a]\n")

    assert_equal [{ "name" => "orders", "tools" => ["lookup_order"] },
                  { "name" => "billing", "tools" => %w[refund invoice], "loading" => "summary",
                    "output_retention" => "30d" },
                  { "name" => "notes", "tools" => ["a"] }], VA::Folder.load(@root).settings["tools"]
  end

  def test_tool_groups_that_use_an_alias_load
    write("agent.yaml", "name: jean\ntools:\n" \
                        "  - name: &n orders\n    loading: &l summary\n    output_retention: &r 30d\n    tools: &t [&x billing]\n" \
                        "  - name: *x\n    loading: *l\n    output_retention: *r\n    tools: [*n]\n" \
                        "  - name: refunds\n    tools: *t\n")

    assert_equal [{ "name" => "orders", "tools" => ["billing"], "loading" => "summary", "output_retention" => "30d" },
                  { "name" => "billing", "tools" => ["orders"], "loading" => "summary", "output_retention" => "30d" },
                  { "name" => "refunds", "tools" => ["billing"] }], VA::Folder.load(@root).settings["tools"]
  end

  # The router checks the range of output_retention. The SDK checks only its form.
  def test_an_output_retention_of_the_right_form_loads
    %w[none 3651d].each do |retention|
      write("agent.yaml", "name: jean\ntools:\n  - name: orders\n    output_retention: #{retention}\n    tools: [a]\n")

      assert_equal retention, VA::Folder.load(@root).settings["tools"].first["output_retention"], retention
    end
  end

  def test_agents_are_read_with_the_keys_the_router_takes_an_empty_list_included
    {
      "agents:\n  - config: billing\n    tool: ask_billing\n    description: Answers questions about invoices.\n" \
      "    timeout_ms: 60000\n    max_tool_rounds: -1\n  - {config: returns, tool: ask_returns}\n" => [
        { "config" => "billing", "tool" => "ask_billing",
          "description" => "Answers questions about invoices.",
          "timeout_ms" => 60_000, "max_tool_rounds" => -1 },
        { "config" => "returns", "tool" => "ask_returns" }
      ],
      "agents: [{config: billing, tool: ask_billing, max_tool_rounds: 0}]\n" => [
        { "config" => "billing", "tool" => "ask_billing", "max_tool_rounds" => 0 }
      ],
      # Whether a value is in range is the router's to say, so it is sent as written.
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout_ms: 0\n" => [
        { "config" => "billing", "tool" => "ask_billing", "timeout_ms" => 0 }
      ],
      "agents:\n  - config: billing\n    tool: ask_billing\n    description:\n    timeout_ms: ~\n    max_tool_rounds: null\n" => [
        { "config" => "billing", "tool" => "ask_billing" }
      ],
      "agents:\n  - config: billing\n    tool: ask_billing\n    description: ''\n" => [
        { "config" => "billing", "tool" => "ask_billing" }
      ],
      "agents: []\n" => []
    }.each do |yaml, want|
      write("agent.yaml", "name: jean\n#{yaml}")

      assert_equal want, VA::Folder.load(@root).settings["agents"], yaml
    end

    ["", "agents:\n", "agents: null\n", "agents: ~\n", "agents:\n  # later\n"].each do |yaml|
      write("agent.yaml", "name: jean\n#{yaml}")

      assert_nil VA::Folder.load(@root).settings["agents"], yaml
    end
  end

  def test_agents_that_cannot_be_read_are_refused_with_their_reason
    {
      "agents: billing\n" => "agents should be a list",
      "agents: {}\n" => "agents should be a list",
      "agents:\n  config: billing\n" => "agents should be a list",
      "agents: true\n" => "agents should be a list",
      "agents:\n  - billing\n" => "agents: each one is a mapping with a config and a tool",
      "agents:\n  - ~\n" => "agents: each one is a mapping with a config and a tool",
      "agents:\n  - [billing]\n" => "agents: each one is a mapping with a config and a tool",
      "agents:\n  - tool: ask_billing\n" => "agents: each one is a mapping with a config and a tool",
      "agents:\n  - config: billing\n" => "agents: each one is a mapping with a config and a tool",
      "agents:\n  - config: ''\n    tool: ask_billing\n" =>
        "agents: each one is a mapping with a config and a tool",
      "agents:\n  - config: billing\n    tool: ''\n" =>
        "agents: each one is a mapping with a config and a tool",
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout: 60000\n" =>
        "unknown agents setting: timeout",
      "agents:\n  - config: 123\n    tool: ask_billing\n" => "agents.config must be a string",
      "agents:\n  - config: billing\n    tool: true\n" => "agents.tool must be a string",
      "agents:\n  - config: billing\n    tool: ask_billing\n    description: [a]\n" =>
        "agents.description must be a string",
      "agents:\n  - config: billing\n    tool: ask_billing\n    description: 42\n" =>
        "agents.description must be a string",
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout_ms: 1m\n" =>
        "agents.timeout_ms must be an integer",
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout_ms: '60000'\n" =>
        "agents.timeout_ms must be an integer",
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout_ms: ''\n" =>
        "agents.timeout_ms must be an integer",
      "agents:\n  - config: billing\n    tool: ask_billing\n    timeout_ms: true\n" =>
        "agents.timeout_ms must be an integer",
      "agents:\n  - config: billing\n    tool: ask_billing\n    max_tool_rounds: 2.5\n" =>
        "agents.max_tool_rounds must be an integer",
      "agents:\n  - config: billing\n    tool: ask_billing\n    max_tool_rounds: four\n" =>
        "agents.max_tool_rounds must be an integer"
    }.each do |yaml, message|
      write("agent.yaml", "name: jean\n#{yaml}")

      error = assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }

      assert_includes error.message, message, yaml
    end
  end

  def test_a_connector_the_file_cannot_bind_is_refused_with_its_reason
    {
      "connectors:\n  - \n" => "a connector needs a name",
      "connectors:\n  - connector: linear\n" => "a connector needs a name",
      "connectors:\n  - name: ''\n" => "a connector needs a name",
      "connectors: linear\n" => "connectors must be a list",
      "connectors: {}\n" => "connectors must be a list",
      "connectors: {a: b}\n" => "connectors must be a list",
      "connectors:\n  - name: x\n    tools: {}\n" => 'connector "x": tools should be a list',
      "connectors:\n  - name: linear\n    tools: []\n" =>
        'connector "linear": tools: [] grants nothing; leave tools out for every tool',
      "connectors:\n  - name: linear\n    tools: list_issues\n" => 'connector "linear": tools should be a list',
      "connectors:\n  - name: linear\n    connection: {id: conn_a}\n" =>
        "connector \"linear\": connection must be user, or an app connection's id or label",
      "connectors:\n  - name: linear\n    connection: ''\n" =>
        "connector \"linear\": connection must be user, or an app connection's id or label",
      "connectors:\n  - name: linear\n    required: sometimes\n" =>
        'connector "linear": required should be true or false',
      "connectors:\n  - name: linear\n    toools: [x]\n" => "a connector has no toools"
    }.each do |yaml, message|
      write("agent.yaml", "name: jean\n#{yaml}")

      error = assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }

      assert_includes error.message, message
    end
  end

  # floor_control is read as written, {} included; which models there are, and whether a wait
  # names one, is the router's to say.
  def test_the_floor_control_is_read_as_written
    { "floor_control:\n  model: stream/chorus-asr\n  max_wait_ms: 800\n" =>
        { "model" => "stream/chorus-asr", "max_wait_ms" => 800 },
      "floor_control: {model: stream/chorus-asr}\n" => { "model" => "stream/chorus-asr" },
      "floor_control:\n  model: stream/chorus-asr\n  max_wait_ms: ~\n" => { "model" => "stream/chorus-asr" },
      "floor_control: {max_wait_ms: 800}\n" => { "max_wait_ms" => 800 },
      "floor_control: {}\n" => {} }.each do |yaml, want|
      write("agent.yaml", "name: jean\n#{yaml}")

      assert_equal want, VA::Folder.load(@root).settings["floor_control"], yaml
    end
    ["floor_control:\n", "floor_control: ~\n"].each do |yaml|
      write("agent.yaml", "name: jean\n#{yaml}")

      assert_nil VA::Folder.load(@root).settings["floor_control"], yaml
    end
  end

  def test_a_floor_control_that_cannot_be_read_is_refused_naming_why
    mapping = "floor_control is a mapping of model and, optionally, max_wait_ms"
    { "floor_control: stream/chorus-asr\n" => mapping, "floor_control: [stream/chorus-asr]\n" => mapping,
      "floor_control: true\n" => mapping, "floor_control: 1\n" => mapping,
      "floor_control:\n  model: stream/chorus-asr\n  mode: act\n" =>
        "mode is not a floor_control setting; model and max_wait_ms are",
      "floor_control:\n  model: 1\n" => "floor_control.model must be a string",
      "floor_control:\n  model: stream/chorus-asr\n  max_wait_ms: soon\n" => "floor_control.max_wait_ms must be an integer",
      "floor_control:\n  model: stream/chorus-asr\n  max_wait_ms: 800.5\n" =>
        "floor_control.max_wait_ms must be an integer" }.each do |yaml, message|
      write("agent.yaml", "name: jean\n#{yaml}")

      error = assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }

      assert_includes error.message, message
    end
  end

  # end_of_turn is gone: its one knob is floor_control's max_wait_ms.
  def test_an_end_of_turn_is_refused_by_name
    write("agent.yaml", "name: jean\nend_of_turn:\n  max_wait_ms: 900\n")

    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }

    assert_includes error.message, "end_of_turn is not a setting"
  end

  def test_the_fingerprint_hashes_agent_yaml_as_written_connectors_included
    write("agent.yaml", "name: jean\n")
    plain = VA::Folder.load(@root).fingerprint
    write("agent.yaml", "name: jean\nconnectors: [linear]\n")

    assert_equal VA::Folder.fingerprint("name: jean\nconnectors: [linear]", "", "", [], [], []),
                 VA::Folder.load(@root).fingerprint
    refute_equal plain, VA::Folder.load(@root).fingerprint
  end

  def test_a_directory_without_a_declaration_is_not_an_agent
    write("instructions.md", "You are Jean.\n")

    assert_raises(VA::ConfigurationError) { VA::Folder.load(@root) }
  end

  def test_the_stamp_records_the_hash_and_when
    write("agent.yaml", "name: jean\n")
    folder = VA::Folder.load(@root)
    assert_nil folder.stamp

    folder.write_stamp("abc")

    recorded = JSON.parse(File.read(File.join(@root, ".agent_sync")))
    assert_equal "abc", recorded["hash"]
    assert_match(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\+00:00\z/, recorded["synced_at"])
    assert_equal "abc", folder.stamp
  end

  def test_plugins_are_refused_with_a_pointer_to_connectors
    ["plugins: [linear]\n", "plugins: [linear, slack]\n", "plugins: linear\n", "plugins: ''\n", "plugins: {}\n",
     "plugins: {linear: true}\n", "plugins: [[]]\n", "plugins: [{name: linear}]\n", "plugins: [~]\n",
     "plugins: [linear]\nconnectors:\n  - linear\n",
     "plugins: [linear]\nconnectors:\n  - name: issues\n    connector: linear\n"].each do |yaml|
      write("agent.yaml", "name: jean\n#{yaml}")

      error = assert_raises(VA::ConfigurationError, yaml) { VA::Folder.load(@root) }

      assert_equal "#{File.join(@root, "agent.yaml")}: plugins is no longer read: plugins were replaced by " \
                   "connectors, so name the provider under connectors", error.message, yaml
    end
  end

  def test_plugins_that_name_nothing_load
    ["plugins: []\n", "plugins:\n", "plugins: ~\n", "plugins: null\n"].each do |yaml|
      write("agent.yaml", "name: jean\n#{yaml}connectors:\n  - linear\n")

      folder = VA::Folder.load(@root)

      assert_equal ["linear"], folder.settings["connectors"].map { |each| each["name"] }, yaml
    end
  end

  def test_connectors_null_loads_without_error_and_is_not_stored
    write("agent.yaml", "name: jean\nconnectors: null\n")

    folder = VA::Folder.load(@root)

    assert_nil folder.settings["connectors"]
  end

  def test_a_non_string_connector_entry_is_treated_as_its_string_value
    write("agent.yaml", "name: jean\nconnectors:\n  - 123\n")

    folder = VA::Folder.load(@root)

    assert_equal "123", folder.settings["connectors"].first["name"]
  end

  SKILL = "---\ndescription: Work it out\n---\nReason it through.\n"

  # What links out of the agent directory, what it leads to and what else is there for it.
  LINKED_OUT = [
    [{ "agent.yaml" => "name: jean\n" }, {}, "agent.yaml", "agent.yaml"],
    [{ "notes.md" => "Elsewhere.\n" }, {}, "instructions.md", "notes.md"],
    [{ "notes.md" => "Elsewhere.\n" }, {}, "guardrail.md", "notes.md"],
    [{ "skills/think.md" => SKILL }, {}, "skills", "skills"],
    [{ "think.md" => SKILL }, {}, "skills/think.md", "think.md"],
    [{ "think/SKILL.md" => SKILL }, {}, "skills/think", "think"],
    [{ "SKILL.md" => SKILL }, {}, "skills/think/SKILL.md", "SKILL.md"],
    [{ "notes.txt" => "Elsewhere.\n" }, { "skills/think/SKILL.md" => SKILL }, "skills/think/notes.txt", "notes.txt"],
    [{ "reference/notes.txt" => "Elsewhere.\n" }, { "skills/think/SKILL.md" => SKILL }, "skills/think/reference",
     "reference"],
    [{ "knowledge/doc.md" => "Elsewhere.\n" }, {}, "knowledge", "knowledge"],
    [{ "doc.md" => "Elsewhere.\n" }, {}, "knowledge/doc.md", "doc.md"],
    [{ "urls.yaml" => "- https://example.com/elsewhere\n" }, {}, "knowledge/urls.yaml", "urls.yaml"],
    [{ "simulations/calls.yaml" => "[]\n" }, {}, "simulations", "simulations"],
    [{ "calls.yaml" => "[]\n" }, {}, "simulations/calls.yaml", "calls.yaml"]
  ].freeze

  # Points +name+, under the agent directory, at +target+.
  def link(name, target)
    path = File.join(@root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.symlink(target, path)
  end

  # What loading the agent directory came to, unless it was refused for +linked+ linking out.
  def not_refused(linked)
    VA::Folder.load(@root)
    "#{linked}: loaded"
  rescue VA::ConfigurationError => e
    "#{linked}: #{e.message}" unless e.message.include?("#{linked} links outside the agent directory")
  end

  def test_a_file_linked_from_outside_the_agent_directory_is_refused
    read = LINKED_OUT.filter_map do |outside, inside, linked, to|
      FileUtils.rm_rf(File.dirname(@root))
      @root = File.join(Dir.mktmpdir, "jean")
      elsewhere = File.join(File.dirname(@root), "elsewhere")
      outside.each do |name, content|
        FileUtils.mkdir_p(File.dirname(File.join(elsewhere, name)))
        File.write(File.join(elsewhere, name), content)
      end
      write("agent.yaml", "name: jean\n") unless linked == "agent.yaml"
      inside.each { |name, content| write(name, content) }
      link(linked, File.join(elsewhere, to))

      not_refused(linked)
    end

    assert_empty read
  end

  def test_a_knowledge_directory_linked_one_level_up_is_refused
    write("agent.yaml", "name: jean\n")
    # Nothing else is up there, so only refusing knowledge/ itself stops a walk reading the
    # agent's own files back through it.
    link("knowledge", File.dirname(@root))

    assert_nil not_refused("knowledge")
  end

  def test_a_link_that_stays_inside_the_agent_directory_is_read
    write("agent.yaml", "name: jean\n")
    write("shared/notes.md", "Be brief.\n")
    write("shared/think.md", SKILL)
    write("shared/pricing.md", "A penny.\n")
    link("instructions.md", "shared/notes.md")
    link("skills/think.md", "../shared/think.md")
    link("knowledge/pricing.md", "../shared/pricing.md")
    # The agent directory is itself reached through a link, as a checkout often is.
    through = File.join(File.dirname(@root), "linked")
    File.symlink(@root, through)

    folder = VA::Folder.load(through)

    assert_equal "Be brief.", folder.instructions
    assert_equal ["Reason it through."], folder.skills.map(&:instructions)
    assert_equal [["pricing.md", "A penny.\n"]], folder.knowledge.map { |document| [document.source, document.text] }
  end

  def test_an_agent_directory_named_relative_to_the_working_directory_keeps_its_links
    write("agent.yaml", "name: jean\n")
    write("shared/pricing.md", "A penny.\n")
    link("knowledge/pricing.md", File.join(@root, "shared/pricing.md"))
    # Relative to the working directory, without changing it under the other tests.
    relative = ("../" * Dir.pwd.count("/")) + @root.delete_prefix("/")

    assert_equal ["pricing.md"], VA::Folder.load(relative).knowledge.map(&:source)

    elsewhere = File.join(File.dirname(@root), "elsewhere")
    FileUtils.mkdir_p(elsewhere)
    File.write(File.join(elsewhere, "notes.md"), "Elsewhere.\n")
    link("instructions.md", File.join(elsewhere, "notes.md"))
    error = assert_raises(VA::ConfigurationError) { VA::Folder.load(relative) }
    assert_includes error.message, "instructions.md links outside the agent directory"
  end

  def test_a_name_that_only_shares_a_prefix_is_compared_as_a_whole
    write("agent.yaml", "name: jean\n")
    write("..shared/a.md", "A penny.\n")
    link("knowledge/a.md", "../..shared/a.md")

    assert_equal ["A penny.\n"], VA::Folder.load(@root).knowledge.map(&:text)

    FileUtils.mkdir_p("#{@root}-2")
    File.write("#{@root}-2/notes.md", "Elsewhere.\n")
    link("instructions.md", "#{@root}-2/notes.md")
    assert_nil not_refused("instructions.md")
  end

  def test_a_link_to_itself_is_refused
    read = %w[instructions.md skills/loop.md knowledge/loop.md simulations/loop.yaml].filter_map do |linked|
      FileUtils.rm_rf(File.dirname(@root))
      @root = File.join(Dir.mktmpdir, "jean")
      write("agent.yaml", "name: jean\n")
      link(linked, File.join(@root, linked))

      not_refused(linked)
    end

    assert_empty read
  end

  def test_hidden_files_are_left_out_of_knowledge
    write("agent.yaml", "name: jean\n")
    write("knowledge/pricing.md", "A penny.\n")
    write("knowledge/.draft.md", "Not yet.\n")
    write("knowledge/.git/notes.md", "Not a document.\n")
    write("knowledge/__pycache__/notes.md", "Not a document.\n")
    write("knowledge/guides/setup.md", "Plug it in.\n")
    write("knowledge/guides/.draft.md", "Not yet.\n")
    write("knowledge/guides/.git/notes.md", "Not a document.\n")

    assert_equal ["guides/setup.md", "pricing.md"], VA::Folder.load(@root).knowledge.map(&:source)
  end

  def test_an_editors_lock_file_in_skills_and_simulations_is_left_out
    lunch = "- name: lunch\n  scenario: Order lunch.\n  assertion: Lunch is ordered.\n"
    write("agent.yaml", "name: jean\n")
    write("instructions.md", "Be brief.\n")
    write("skills/think.md", SKILL)
    write("skills/.draft.md", SKILL)
    write("knowledge/pricing.md", "A penny.\n")
    write("simulations/calls.yaml", lunch)
    write("simulations/.draft.yaml", lunch.sub("lunch", "draft"))
    # What Emacs leaves beside a file with unsaved edits: a link to who is editing it.
    link("skills/.#think.md", "jean@laptop.4242:1732500000")
    link("simulations/.#calls.yaml", "jean@laptop.4242:1732500000")

    folder = VA::Folder.load(@root)

    assert_equal "Be brief.", folder.instructions
    assert_equal ["think"], folder.skills.map(&:name)
    assert_equal ["pricing.md"], folder.knowledge.map(&:source)
    assert_equal ["lunch"], folder.simulations.map(&:name)
  end
end
