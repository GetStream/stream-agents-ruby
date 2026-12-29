# frozen_string_literal: true

require "date"
require "digest"
require "json"
require "psych"
require "time"

module GetStream
  module Agents
    # A kind of work worth handing to the slower model.
    #
    # There is nothing behind a skill but a better model and more time. What it declares is
    # the description the fast model chooses by, and the instructions the slow one answers
    # under.
    #
    # @!attribute deadline
    #   How long the work may run before it is abandoned, in seconds. nil leaves the
    #   backend's default.
    # @!attribute files
    #   What a skill folder brings beside its SKILL.md: slash path relative to the folder,
    #   to the file's text.
    Skill = Data.define(:name, :description, :instructions, :capture_video, :deadline, :files) do
      def initialize(name:, description:, instructions:, capture_video: false, deadline: nil, files: {})
        super
      end

      # The skill as a session request or a sync request takes it.
      def request
        rendered = { name: name, description: description, instructions: instructions,
                     capture_video: capture_video }
        rendered[:deadline_ms] = (deadline * 1000).to_i if deadline&.positive?
        rendered[:files] = files unless files.empty?
        rendered
      end
    end

    # One file from an agent's knowledge directory, as it will be ingested.
    Document = Data.define(:source, :text)

    # One page from knowledge/urls.yaml. A page is a subscription rather than a copy.
    #
    # @!attribute refresh_hours
    #   How often the backend reads the page again on its own. nil is never.
    KnowledgeURL = Data.define(:url, :title, :description, :refresh_hours) do
      def initialize(url:, title: "", description: "", refresh_hours: nil)
        super
      end

      def declaration
        { url: url, title: (title unless title.empty?), description: (description unless description.empty?),
          refresh_hours: refresh_hours }.compact
      end
    end

    # One conversation a simulations/*.yaml file declares, run against the agent the
    # directory is. A file holds a list of them, so related ones can share a file.
    Simulation = Data.define(:name, :scenario, :assertion, :mode, :variations, :max_turns, :caller_target,
                             :judge_target, :caller_stt, :caller_tts, :caller_voice, :tags) do
      def initialize(name:, scenario:, assertion:, mode: "", variations: 0, max_turns: 0, caller_target: "",
                     judge_target: "", caller_stt: "", caller_tts: "", caller_voice: "", tags: nil)
        super
      end

      # The simulation as syncAgent takes it. Only what the file says is sent.
      def declaration
        fields = to_h
        declared = { name: name, scenario: scenario, assertion: assertion }
        %i[mode caller_target judge_target caller_stt caller_tts caller_voice].each do |key|
          declared[key] = fields[key] unless fields[key].empty?
        end
        declared[:variations] = variations if variations.positive?
        declared[:max_turns] = max_turns if max_turns.positive?
        declared[:tags] = tags if tags && !tags.empty?
        declared
      end

      # The simulation the way Go's json.Marshal writes agents.Simulation, which is what the
      # fingerprint hashes.
      def go_json
        fields = to_h.map do |key, value|
          rendered =
            case value
            when Integer then value.to_s
            when nil then "null"
            when Hash then "{#{value.sort.map { |k, v| "#{Simulation.go_string(k)}:#{Simulation.go_string(v)}" }.join(",")}}"
            else Simulation.go_string(value)
            end
          "\"#{key}\":#{rendered}"
        end
        "{#{fields.join(",")}}"
      end

      # A string as Go's encoding/json writes one: HTML characters and the line and paragraph
      # separators escaped, and control characters in lowercase hex.
      def self.go_string(text)
        escaped = text.to_s.gsub(/["\\\u0000-\u001f<>&\u2028\u2029]/) do |char|
          case char
          when '"' then '\\"'
          when "\\" then "\\\\"
          when "\n" then "\\n"
          when "\r" then "\\r"
          when "\t" then "\\t"
          when "\b" then "\\b"
          when "\f" then "\\f"
          else format("\\u%04x", char.ord)
          end
        end
        "\"#{escaped}\""
      end
    end

    # An agent written down as a directory.
    #
    #   agents/jean/
    #     agent.yaml          required: what the agent is called and what it runs on
    #     instructions.md
    #     guardrail.md
    #     skills/think.md
    #     skills/pdf/SKILL.md a skill as a folder, with the files it brings beside it
    #     knowledge/pricing.md
    #     knowledge/urls.yaml
    #     simulations/lunch.yaml
    #     .agent_sync         written by Agent#sync: the fingerprint last synced, and when
    #
    # The fingerprint is taken exactly the way the Go and Python SDKs take it, so a stamp any
    # of them wrote is understood by the others.
    class Folder
      AGENT_FILE = "agent.yaml"
      STAMP_FILE = ".agent_sync"
      INSTRUCTIONS_FILE = "instructions.md"
      GUARDRAIL_FILE = "guardrail.md"
      SKILLS_DIR = "skills"
      SKILL_FILE = "SKILL.md"
      KNOWLEDGE_DIR = "knowledge"
      SIMULATIONS_DIR = "simulations"
      URLS_FILE = "urls.yaml"

      # The extensions a knowledge directory is read from. A model looks things up in prose,
      # not in a binary.
      READABLE = %w[.md .mdx .txt .rst .yaml .yml].freeze

      SETTING_STRINGS = %w[name description mode stt tts sts voice llm harness subagent search sandbox].freeze
      SETTING_LISTS = %w[keyterms].freeze
      SETTINGS = (SETTING_STRINGS + SETTING_LISTS +
                  %w[greeting tags video dispatch connectors tools agents sandbox_options floor_control]).freeze
      SANDBOX_LISTS = %w[setup allowed_domains network_allow_list].freeze
      SANDBOX_SIZES = %w[cpu memory_gb disk_gb].freeze
      SANDBOX_KEYS = (SANDBOX_LISTS + SANDBOX_SIZES + %w[image timeout network]).freeze
      GREETING_KEYS = %w[text mode].freeze
      VIDEO_KEYS = %w[source max_frames].freeze
      DISPATCH_KEYS = %w[incoming_call text].freeze
      FLOOR_CONTROL_KEYS = %w[model max_wait_ms].freeze
      PAGE_KEYS = %w[url title description refresh_hours].freeze
      CONNECTOR_KEYS = %w[name connector tools connection required].freeze
      AGENT_KEYS = %w[config tool description timeout_ms max_tool_rounds].freeze
      TOOL_GROUP_KEYS = %w[name tools loading output_retention definitions].freeze
      TOOL_DEFINITION_KEYS = %w[name description parameters display_title approval].freeze
      TOOL_APPROVAL_KEYS = %w[title message reason_argument allow_title decline_title].freeze
      TOOL_LOADINGS = %w[full summary deferred].freeze
      TOOL_GROUP_NAME = /\A[a-z][a-z0-9_-]{0,62}\z/
      TOOL_OUTPUT_RETENTION = /\A(none|[1-9][0-9]*[hd])\z/
      TOOL_GROUP_NAME_FORM = "name is a lowercase letter, then up to 62 lowercase letters, digits, - or _"
      TOOL_OUTPUT_RETENTION_FORM = "output_retention is none, a number of hours such as 12h, or a number of days such as 30d"
      YAML_STRING_TAG = "tag:yaml.org,2002:str"
      YAML_NULLS = ["", "~", "null", "Null", "NULL"].freeze
      YAML_FLOAT = /\A[-+]?(?:\.[0-9]+|[0-9]+(?:\.[0-9]*)?)(?:[eE][-+]?[0-9]+)?\z/
      SIMULATION_STRINGS = %w[name scenario assertion mode caller_target judge_target caller_stt caller_tts
                              caller_voice].freeze
      SIMULATION_INTEGERS = %w[variations max_turns].freeze
      SIMULATION_KEYS = (SIMULATION_STRINGS + SIMULATION_INTEGERS + %w[tags]).freeze

      attr_reader :path, :name, :declaration, :settings, :instructions, :guardrail, :skills,
                  :knowledge, :knowledge_urls, :simulations

      # Reads an agent directory.
      #
      # agent.yaml is what makes a directory an agent, so it is required. Everything else is
      # optional.
      #
      # @raise [ConfigurationError] for a directory that is not an agent, or one that says
      #   something this cannot read.
      def self.load(path)
        new(path)
      end

      def initialize(path)
        @path = File.expand_path(path)
        raise ConfigurationError, "#{path} is not an agent directory" unless File.directory?(@path)

        # What is loaded is what the directory holds: a link out of it is refused wherever it is.
        @real = File.realpath(@path)
        declared = File.join(@path, AGENT_FILE)
        unless inside(declared) && File.file?(declared)
          raise ConfigurationError, "#{path} has no #{AGENT_FILE}, so it is not an agent directory"
        end

        raw = read(declared)
        @declaration = raw.strip
        @settings = Folder.declare(raw, declared)
        @name = @settings["name"].to_s.empty? ? File.basename(@path) : @settings["name"]
        @instructions = optional(INSTRUCTIONS_FILE)
        @guardrail = optional(GUARDRAIL_FILE)
        @skills = load_skills
        @knowledge = load_knowledge
        @knowledge_urls = load_urls
        @simulations = load_simulations
      end

      # A fingerprint of the directory. The same files produce the same hash in every SDK.
      def fingerprint
        Folder.fingerprint(@declaration, @instructions, @guardrail, @skills, @knowledge, @knowledge_urls,
                           @simulations)
      end

      # The fingerprint the directory was last synced under, or nil when it never was or the
      # stamp cannot be read.
      def stamp
        recorded = JSON.parse(File.read(File.join(@path, STAMP_FILE)))
        recorded.is_a?(Hash) ? recorded["hash"] : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      # Records what was synced and when, so a second sync can do nothing.
      def write_stamp(hash)
        Folder.write_stamp(@path, STAMP_FILE, hash)
      end

      # The stamp format, shared with a router folder's .router_sync.
      def self.write_stamp(directory, file, hash)
        synced_at = Time.now.utc.strftime("%Y-%m-%dT%H:%M:%S+00:00")
        File.write(File.join(directory, file), "#{JSON.generate({ hash: hash, synced_at: synced_at })}\n")
      end

      # Ported from Go's fingerprint byte for byte: the bool and the float are written the
      # way Python prints them, which is what keeps the three SDKs' fingerprints the same.
      #
      # A page's refresh_hours and the simulations are written only when there are some, so a
      # directory without them keeps the fingerprint it always had.
      def self.fingerprint(declaration, instructions, guardrail, skills, knowledge, pages, simulations = nil)
        digest = Digest::MD5.new
        digest << "#{declaration}\n#{instructions}\n#{guardrail}"
        skills.sort_by(&:name).each do |skill|
          digest << "\nskill:#{skill.name}\n#{skill.description}\n#{skill.instructions}" \
                    "#{skill.capture_video ? "True" : "False"}\n"
          digest << seconds(skill.deadline) if skill.deadline&.positive?
          skill.files.sort.each { |path, text| digest << "\nfile:#{path}\n#{text}" }
        end
        knowledge.sort_by(&:source).each do |document|
          digest << "\nknowledge:#{document.source}\n#{document.text}"
        end
        pages.each do |page|
          digest << "\nurl:#{page.url}\n#{page.title}\n#{page.description}"
          digest << "\nrefresh_hours:#{page.refresh_hours}" if page.refresh_hours
        end
        if simulations
          digest << "\nsimulations:"
          simulations.each { |simulation| digest << simulation.go_json }
        end
        digest.hexdigest
      end

      # Go's strconv.FormatFloat(s, 'f', -1, 64), with ".0" added the way Python writes a
      # whole float.
      def self.seconds(value)
        text = value.to_f.to_s
        text = format("%.17g", value.to_f).sub(/\.?0+\z/, "") if text.include?("e")
        text.include?(".") ? text : "#{text}.0"
      end

      # Reads agent.yaml. A key nobody knows is refused rather than dropped, since a
      # misspelled llm that goes quietly is a config running on a model the file does not
      # name.
      def self.declare(raw, file = AGENT_FILE)
        # safe_load reads a plain date as a Date, also in the parameters of a tool definition. The node reader reads the
        # same date as text. Date and Time are permitted so that the load does not stop.
        parsed = Psych.safe_load(raw, permitted_classes: [Date, Time], aliases: true) || {}
        raise ConfigurationError, "#{file} should be a mapping of settings" unless parsed.is_a?(Hash)

        refuse_plugins(parsed, file)
        unknown = parsed.keys.map(&:to_s) - SETTINGS
        unless unknown.empty?
          raise ConfigurationError, "#{file}: #{unknown.join(", ")} is not a setting; #{SETTINGS.join(", ")} are"
        end

        # The code reads the tool definitions from the nodes. A node stores the text as written, the style and the tag
        # of its scalar. safe_load gives YAML 1.1 types. In YAML 1.1, yes is true.
        nodes = parsed.empty? ? {} : written_fields(unalias(Psych.parse(raw).root))
        settings = parsed.to_h do |key, value|
          key = key.to_s
          [key, setting(key, value, file, nodes[key])]
        end
        settings
      rescue Psych::Exception => e
        raise ConfigurationError, "#{file}: #{e.message}"
      end

      # Connectors replaced plugins. A key that names none was never sent, so it still loads
      # and is dropped.
      def self.refuse_plugins(parsed, file)
        declared = parsed.delete("plugins")
        return if declared.nil? || declared == []

        raise ConfigurationError,
              "#{file}: plugins is no longer read: plugins were replaced by connectors, " \
              "so name the provider under connectors"
      end

      def self.setting(key, value, file, node)
        return value if value.nil?

        case key
        when *SETTING_STRINGS
          raise ConfigurationError, "#{file}: #{key} should be a string" if value.is_a?(Hash) || value.is_a?(Array)

          value.to_s
        when *SETTING_LISTS
          unless value.is_a?(Array) && value.none? { |each| each.is_a?(Hash) || each.is_a?(Array) }
            raise ConfigurationError, "#{file}: #{key} should be a list"
          end

          value.map(&:to_s)
        when "tags"
          raise ConfigurationError, "#{file}: tags should be a mapping" unless value.is_a?(Hash)

          value.to_h { |name, label| [name.to_s, label.to_s] }
        when "greeting" then greeting(value, file)
        when "video" then video(value, file)
        when "dispatch" then dispatch(value, file)
        when "connectors" then connectors(value, file)
        when "tools" then tools(value, file, node)
        when "agents" then agents(value, file, node)
        when "sandbox_options" then sandbox_options(value, file)
        when "floor_control" then floor_control(value, file)
        end
      end

      # The model that controls the agent's floor and, optionally, how long a caller may wait
      # once they stop, as written: {} is no choice again, which the router's default rules, and a key whose
      # value is null is left out. Only the shape is read here; which models there are, and
      # whether a wait names one, is the router's to say.
      def self.floor_control(value, file)
        unless value.is_a?(Hash)
          raise ConfigurationError, "#{file}: floor_control is a mapping of model and, optionally, max_wait_ms"
        end

        unknown = value.keys.map(&:to_s) - FLOOR_CONTROL_KEYS
        unless unknown.empty?
          raise ConfigurationError,
                "#{file}: #{unknown.join(", ")} is not a floor_control setting; model and max_wait_ms are"
        end

        value.to_h do |key, setting|
          key = key.to_s
          next [key, nil] if setting.nil?

          if key == "model"
            raise ConfigurationError, "#{file}: floor_control.model must be a string" unless setting.is_a?(String)
          else
            raise ConfigurationError, "#{file}: floor_control.max_wait_ms must be an integer" unless setting.is_a?(Integer)
          end
          [key, setting]
        end.compact
      end

      # How the sandbox is built and what code in it may reach, as the sync takes it. Outbound
      # network is blocked unless network or an allow list opens it.
      def self.sandbox_options(value, file)
        raise ConfigurationError, "#{file}: sandbox_options should be a mapping" unless value.is_a?(Hash)

        unknown = value.keys.map(&:to_s) - SANDBOX_KEYS
        raise ConfigurationError, "#{file}: sandbox_options has no #{unknown.join(", ")}" unless unknown.empty?

        value.to_h do |key, setting|
          key = key.to_s
          case key
          when *SANDBOX_LISTS
            raise ConfigurationError, "#{file}: sandbox_options.#{key} should be a list" unless setting.nil? || setting.is_a?(Array)

            [key, (setting || []).map(&:to_s)]
          when *SANDBOX_SIZES
            unless setting.is_a?(Integer) && !setting.negative?
              raise ConfigurationError, "#{file}: sandbox_options.#{key} must be a whole number"
            end

            [key, setting]
          when "network"
            raise ConfigurationError, "#{file}: sandbox_options.network must be true or false" unless [true, false].include?(setting)

            [key, setting]
          when "timeout" then ["timeout_ms", sandbox_timeout(setting, file)]
          else [key, setting.to_s]
          end
        end
      end

      def self.sandbox_timeout(value, file)
        seconds = begin
          deadline(value.to_s)
        rescue ConfigurationError
          0
        end
        unless seconds.positive? && seconds <= 30 * 60
          raise ConfigurationError, "#{file}: sandbox_options.timeout must be a duration up to 30m"
        end

        (seconds * 1000).round
      end

      # The connectors whose tools the agent may call, each a name alone or a mapping. A null
      # entry is refused, since dropping it would sync an empty list and wipe the stored
      # bindings.
      def self.connectors(value, file)
        raise ConfigurationError, "#{file}: connectors must be a list" unless value.is_a?(Array)

        value.map { |entry| connector(entry, file) }
      end

      # The app's other text agents this one may hand work to, each offered to its model as a tool.
      # Only the shape is read here; whether a value is in range, a tool name is well formed, or
      # the agent named exists and may be handed work is the router's to say, on every sync.
      def self.agents(value, file, node)
        raise ConfigurationError, "#{file}: agents should be a list" unless value.is_a?(Array)

        value.zip(node.children).map { |item, written| child_agent(item, file, written) }
      end

      def self.child_agent(item, file, node)
        unless item.is_a?(Hash)
          raise ConfigurationError, "#{file}: agents: each one is a mapping with a config and a tool"
        end

        fields = item.transform_keys(&:to_s)
        unknown = (written_fields(node).keys - AGENT_KEYS).min
        raise ConfigurationError, "#{file}: unknown agents setting: #{unknown}" if unknown

        config = child_agent_text(fields["config"], "config", file)
        tool = child_agent_text(fields["tool"], "tool", file)
        if config.nil? || tool.nil?
          raise ConfigurationError, "#{file}: agents: each one is a mapping with a config and a tool"
        end

        {
          "config" => config,
          "tool" => tool,
          "description" => child_agent_text(fields["description"], "description", file),
          "timeout_ms" => child_agent_integer(fields["timeout_ms"], "timeout_ms", file),
          "max_tool_rounds" => child_agent_integer(fields["max_tool_rounds"], "max_tool_rounds", file)
        }.compact
      end

      def self.child_agent_text(value, key, file)
        return nil if value.nil? || value == ""
        return value if value.is_a?(String)

        raise ConfigurationError, "#{file}: agents.#{key} must be a string"
      end

      def self.child_agent_integer(value, key, file)
        return nil if value.nil?
        return value if value.is_a?(Integer)

        raise ConfigurationError, "#{file}: agents.#{key} must be an integer"
      end

      # The groups of SDK functions that the agent can call. The old tools mapping is refused, and
      # the refusal tells where each of its settings moved. This code checks only the form. The
      # router checks the range of output_retention and the names that two groups use.
      def self.tools(value, file, node)
        if value.is_a?(Hash)
          raise ConfigurationError,
                "#{file}: tools is a list of groups, each with a name and its tools, such as " \
                "- {name: booking, loading: full, tools: [lookup_booking]}; progressive: true is now " \
                "loading: summary, and output_retention moves onto each group"
        end
        raise ConfigurationError, "#{file}: tools must be a list of groups" unless value.is_a?(Array)

        value.zip(node.children).map { |group, written| tool_group(group, file, written) }
      end

      def self.tool_group(group, file, node)
        raise ConfigurationError, "#{file}: a tool group is a mapping with a name and its tools" unless group.is_a?(Hash)

        fields = group.transform_keys(&:to_s)
        # The keys come from the node, because safe_load applies a merge key (<<). The Go, .NET
        # and Rust readers refuse a merge key in a tool group.
        unknown = (written_fields(node).keys - TOOL_GROUP_KEYS).min
        raise ConfigurationError, "#{file}: unknown tool group setting: #{unknown}" if unknown

        name = tool_group_name(fields["name"], file)
        tools = fields["tools"]
        raise ConfigurationError, "#{file}: tool group #{name.inspect} names no tools" unless tools.is_a?(Array) && !tools.empty?
        unless tools.all?(String)
          raise ConfigurationError, "#{file}: tool group #{name.inspect} should name its tools as text"
        end

        { "name" => name, "tools" => tools,
          "loading" => tool_loading(fields["loading"], name, file),
          "output_retention" => tool_output_retention(fields["output_retention"], name, file),
          "definitions" => tool_definitions(written_fields(node)["definitions"], name, file) }.compact
      end

      def self.tool_group_name(name, file)
        raise ConfigurationError, "#{file}: a tool group needs a name" if name.nil? || name == ""
        return name if name.is_a?(String) && name.match?(TOOL_GROUP_NAME)

        if name.is_a?(Hash) || name.is_a?(Array)
          raise ConfigurationError, "#{file}: a tool group #{TOOL_GROUP_NAME_FORM}"
        end

        raise ConfigurationError, "#{file}: tool group \"#{name}\": #{TOOL_GROUP_NAME_FORM}"
      end

      # A loading or output_retention that is null or empty is left out, so the router's default applies.
      def self.tool_loading(loading, name, file)
        return nil if loading.nil? || loading == ""
        return loading if TOOL_LOADINGS.include?(loading)

        shown = loading.is_a?(Hash) || loading.is_a?(Array) ? "" : ", not \"#{loading}\""
        raise ConfigurationError, "#{file}: tool group #{name.inspect}: loading is #{TOOL_LOADINGS.join(", ")}#{shown}"
      end

      def self.tool_output_retention(retention, name, file)
        return nil if retention.nil? || retention == ""
        return retention if retention.is_a?(String) && retention.match?(TOOL_OUTPUT_RETENTION)

        shown = retention.is_a?(Hash) || retention.is_a?(Array) ? "" : ", not \"#{retention}\""
        raise ConfigurationError, "#{file}: tool group #{name.inspect}: #{TOOL_OUTPUT_RETENTION_FORM}#{shown}"
      end

      # Reads one definition for each function of the group that a device runs. The router checks that each name is in
      # the tools of the group. The router also checks the size of each value.
      def self.tool_definitions(node, group, file)
        return nil if unset?(node) || (node.is_a?(Psych::Nodes::Sequence) && node.children.empty?)
        unless node.is_a?(Psych::Nodes::Sequence)
          raise ConfigurationError,
                "#{file}: tool group #{group.inspect}: definitions must be a list, one mapping for each function"
        end

        node.children.map { |definition| tool_definition(definition, group, file) }
      end

      def self.tool_definition(node, group, file)
        unless node.is_a?(Psych::Nodes::Mapping)
          raise ConfigurationError,
                "#{file}: tool group #{group.inspect}: a tool definition is a mapping with a name and a description"
        end

        fields = written_fields(node)
        unknown = (fields.keys - TOOL_DEFINITION_KEYS).min
        raise ConfigurationError, "#{file}: unknown tool definition setting: #{unknown}" if unknown

        name = fields["name"]
        if unset?(name) || !name.is_a?(Psych::Nodes::Scalar)
          raise ConfigurationError, "#{file}: tool group #{group.inspect}: a tool definition needs a name"
        end

        name = name.value
        description = written_text(fields["description"], "description", name, file)
        display_title = written_text(fields["display_title"], "display_title", name, file)
        parameters = fields["parameters"]
        unless unset?(parameters) || parameters.is_a?(Psych::Nodes::Mapping)
          raise ConfigurationError,
                "#{file}: tool definition \"#{name}\": parameters must be a JSON Schema object, such as {type: object}"
        end
        approval = fields["approval"]
        unless unset?(approval) || approval.is_a?(Psych::Nodes::Mapping)
          raise ConfigurationError, "#{file}: tool definition \"#{name}\": approval must be a mapping with a title"
        end

        { "name" => name, "description" => description, "display_title" => display_title,
          "parameters" => (json_value(parameters) if parameters.is_a?(Psych::Nodes::Mapping)),
          "approval" => (tool_approval(approval, name, file) if approval.is_a?(Psych::Nodes::Mapping)) }.compact
      end

      # The sync sends approval: {} as {}. The router refuses an approval with no title.
      def self.tool_approval(node, name, file)
        fields = written_fields(node)
        unknown = (fields.keys - TOOL_APPROVAL_KEYS).min
        raise ConfigurationError, "#{file}: unknown approval setting: #{unknown}" if unknown

        TOOL_APPROVAL_KEYS.to_h { |key| [key, written_text(fields[key], "approval #{key}", name, file)] }.compact
      end

      # Returns the text of a scalar as written, or nil when the scalar is not set. Refuses a list or a mapping.
      def self.written_text(node, label, name, file)
        return nil if unset?(node)
        return node.value if node.is_a?(Psych::Nodes::Scalar)

        raise ConfigurationError, "#{file}: tool definition \"#{name}\": #{label} must be text"
      end

      # Converts a node of a JSON Schema to the value that the sync sends. The conversion uses the types of the YAML
      # 1.2 core schema. A quoted scalar or a !!str scalar is a string. A plain scalar is a string when it is not a
      # null, a boolean or a number.
      def self.json_value(node)
        case node
        when Psych::Nodes::Mapping then written_fields(node).transform_values { |value| json_value(value) }
        when Psych::Nodes::Sequence then node.children.map { |child| json_value(child) }
        else json_scalar(node)
        end
      end

      def self.json_scalar(node)
        text = node.value
        return text if node.style != Psych::Nodes::Scalar::PLAIN || node.tag == YAML_STRING_TAG
        return nil if YAML_NULLS.include?(text)

        case text
        when "true", "True", "TRUE" then true
        when "false", "False", "FALSE" then false
        when /\A0o[0-7]+\z/ then text[2..].to_i(8)
        when /\A0x[0-9a-fA-F]+\z/ then text[2..].to_i(16)
        when /\A[-+]?[0-9]+\z/ then Integer(text, 10)
        when YAML_FLOAT then text.to_f
        else text
        end
      end

      # Returns the pairs of a mapping node as a hash. Each hash key is the text of the key node. A key that is not a
      # scalar has the text "". If a key occurs more than once, the last value replaces the earlier values, as in
      # safe_load.
      def self.written_fields(node)
        node.children.each_slice(2).to_h { |key, value| [key.is_a?(Psych::Nodes::Scalar) ? key.value : "", value] }
      end

      # Returns true for a node that is left out, a plain null or an empty text.
      def self.unset?(node)
        node.nil? || (node.is_a?(Psych::Nodes::Scalar) && (node.value.empty? || plain_null?(node)))
      end

      def self.plain_null?(node)
        node.style == Psych::Nodes::Scalar::PLAIN && node.tag != YAML_STRING_TAG && YAML_NULLS.include?(node.value)
      end

      # Puts the node of its anchor in place of each alias, in document order, as safe_load does.
      def self.unalias(node, anchors = {})
        return anchors.fetch(node.anchor) if node.is_a?(Psych::Nodes::Alias)

        anchors[node.anchor] = node if node.anchor
        node.children&.map! { |child| unalias(child, anchors) }
        node
      end

      def self.connector(entry, file)
        case entry
        when Hash
          unknown = entry.keys.map(&:to_s) - CONNECTOR_KEYS
          raise ConfigurationError, "#{file}: a connector has no #{unknown.join(", ")}" unless unknown.empty?

          fields = entry.transform_keys(&:to_s)
        when Array then raise ConfigurationError, "#{file}: a connector is a name, or a mapping naming one"
        else
          fields = { "name" => entry }
        end
        name = connector_scalar(fields["name"], "name", file).to_s
        raise ConfigurationError, "#{file}: a connector needs a name" if name.empty?

        { "name" => name, "connector" => connector_scalar(fields["connector"], "connector", file).to_s,
          "tools" => connector_tools(fields["tools"], name, file),
          "connection" => connector_connection(fields["connection"], name, file),
          "required" => connector_required(fields["required"], name, file) }
      end

      def self.connector_scalar(value, key, file)
        raise ConfigurationError, "#{file}: connector #{key} should be a string" if value.is_a?(Hash) || value.is_a?(Array)

        value
      end

      # Names or path patterns, as written. nil, whether the key was left out or null, is every
      # tool; an empty list grants nothing and is refused.
      def self.connector_tools(value, name, file)
        return nil if value.nil?

        unless value.is_a?(Array) && value.none? { |each| each.is_a?(Hash) || each.is_a?(Array) }
          raise ConfigurationError, "#{file}: connector #{name.inspect}: tools should be a list"
        end
        if value.empty?
          raise ConfigurationError,
                "#{file}: connector #{name.inspect}: tools: [] grants nothing; leave tools out for every tool"
        end

        value.map(&:to_s)
      end

      def self.connector_connection(value, name, file)
        return nil if value.nil?

        if value.is_a?(Hash) || value.is_a?(Array) || value.to_s.empty?
          raise ConfigurationError,
                "#{file}: connector #{name.inspect}: connection must be user, or an app connection's id or label"
        end

        value.to_s
      end

      def self.connector_required(value, name, file)
        return value if value.nil? || value == true || value == false

        raise ConfigurationError, "#{file}: connector #{name.inspect}: required should be true or false"
      end

      # Reads the greeting that the agent says when it joins a call. The greeting is a string, or a
      # mapping with the keys text and mode. With the mode exact, the agent says the text word for word.
      # With the mode variation, the model rewords the text on every call. If a greeting has no
      # mode, the mode is variation, as in the Go SDK. The router checks the mode.
      def self.greeting(value, file)
        raise ConfigurationError, "#{file}: greeting must be a string, or a mapping with the keys \"text\" and \"mode\"" if value.is_a?(Array)
        return { "text" => value.to_s, "mode" => "variation" } unless value.is_a?(Hash)

        unknown = value.keys.map(&:to_s) - GREETING_KEYS
        raise ConfigurationError, "#{file}: greeting has no #{unknown.join(", ")}" unless unknown.empty?

        greeting = value.to_h { |key, setting| [key.to_s, setting&.to_s] }.compact
        greeting["mode"] = "variation" if greeting["mode"].to_s.empty?
        greeting
      end

      # What the agent leaves to the application's own dispatch worker, each "enabled" or
      # "disabled". The router checks the values.
      def self.dispatch(value, file)
        raise ConfigurationError, "#{file}: dispatch should be a mapping" unless value.is_a?(Hash)

        unknown = value.keys.map(&:to_s) - DISPATCH_KEYS
        raise ConfigurationError, "#{file}: dispatch has no #{unknown.join(", ")}" unless unknown.empty?

        value.to_h { |key, setting| [key.to_s, setting&.to_s] }.compact
      end

      def self.video(value, file)
        raise ConfigurationError, "#{file}: video should be a mapping" unless value.is_a?(Hash)

        unknown = value.keys.map(&:to_s) - VIDEO_KEYS
        raise ConfigurationError, "#{file}: video has no #{unknown.join(", ")}" unless unknown.empty?

        frames = value["max_frames"] || 0
        frames = 1 if frames.zero?
        unless frames.is_a?(Integer) && frames.between?(1, 8)
          raise ConfigurationError, "#{file}: video.max_frames must be an integer from 1 to 8"
        end

        { "source" => value["source"]&.to_s, "max_frames" => frames }.compact
      end

      # Reads a skill file: frontmatter between --- lines, then the instructions. The keys
      # read are name, description, capture_video and deadline, which is a Go duration such
      # as "30s", or a bare number of seconds.
      def self.parse_skill(name, content)
        frontmatter, body = cut_frontmatter(content)
        fields = { name: name, description: "", capture_video: false, deadline: nil }
        frontmatter.to_s.each_line do |line|
          line = line.strip
          next if line.empty? || line.start_with?("#")

          key, separator, value = line.partition(":")
          raise ConfigurationError, "#{line.inspect} is not a key and a value" if separator.empty?

          value = value.strip.gsub(/\A["']+|["']+\z/, "")
          case key.strip
          when "name" then fields[:name] = value
          when "description" then fields[:description] = value
          when "capture_video"
            raise ConfigurationError, "capture_video must be true or false" unless %w[true false].include?(value)

            fields[:capture_video] = value == "true"
          when "deadline" then fields[:deadline] = deadline(value)
          end
        end

        instructions = body.strip
        if fields[:description].empty?
          raise ConfigurationError, "a skill needs a description, since it is all the fast model sees"
        end
        if instructions.empty?
          raise ConfigurationError, "a skill needs instructions, since they are what the subagent answers under"
        end

        Skill.new(instructions: instructions, **fields)
      end

      UNITS = { "ns" => 1, "us" => 1_000, "µs" => 1_000, "μs" => 1_000, "ms" => 1_000_000,
                "s" => 1_000_000_000, "m" => 60_000_000_000, "h" => 3_600_000_000_000 }.freeze

      # A Go duration or a bare number of seconds, as seconds. Taken through whole
      # nanoseconds the way time.Duration holds it, so the fingerprint matches Go's.
      def self.deadline(value)
        nanoseconds =
          if value.match?(/\A[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\z/)
            (Float(value) * 1_000_000_000).to_i
          else
            parts = value.scan(/(\d+\.?\d*|\.\d+)(ns|us|µs|μs|ms|s|m|h)/)
            raise ConfigurationError, "#{value.inspect} is not a deadline" if parts.empty? || parts.join != value.delete("+")

            parts.sum { |number, unit| (Float(number) * UNITS.fetch(unit)).to_i }
          end
        nanoseconds / 1_000_000_000.0
      end

      def self.cut_frontmatter(content)
        trimmed = content.sub(/\A[\uFEFF \t\r\n]+/, "")
        return [nil, content] unless trimmed.start_with?("---")

        rest = trimmed.delete_prefix("---").sub(/\A[\r\n]+/, "")
        frontmatter, separator, body = rest.partition("\n---")
        return [nil, content] if separator.empty?

        [frontmatter, body.sub(/\A[-\r\n]+/, "")]
      end

      private

      def optional(file)
        full = File.join(@path, file)
        inside(full) && File.file?(full) ? read(full).strip : ""
      end

      # The real path of +path+, or nil when nothing is there. One outside the agent directory is
      # refused, as a link left pointing elsewhere on the machine would be, and so is a link that
      # goes round in a loop, which leads nowhere inside it either.
      def inside(path)
        real = File.realpath(path)
        return real if real == @real || real.start_with?("#{@real}/")

        raise ConfigurationError, "#{path} links outside the agent directory"
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue Errno::ELOOP
        raise ConfigurationError, "#{path} links outside the agent directory"
      end

      # Reads +file+ from where it really is, once +inside+ has let it through.
      def read(file)
        File.read(inside(file) || file)
      end

      # A skill is either a markdown file, or a folder holding a SKILL.md and whatever files
      # it comes with, nested as deep as they are.
      def load_skills
        directory = File.join(@path, SKILLS_DIR)
        return [] unless File.directory?(directory)

        inside(directory)
        declared = {}
        Dir.children(directory).sort.filter_map do |entry|
          next if skipped?(entry)

          folder = File.join(directory, entry)
          # Before the checks below, which take a link going round in a loop for nothing there.
          inside(folder)
          if File.directory?(folder)
            name = entry
            file = File.join(folder, SKILL_FILE)
            raise ConfigurationError, "#{folder} has no #{SKILL_FILE}, so it is not a skill" unless File.file?(file)
          elsif File.file?(folder) && File.extname(entry) == ".md"
            name = File.basename(entry, ".md")
            file = folder
          else
            next
          end
          raise ConfigurationError, "skill #{name.inspect} is both #{declared[name]} and #{entry}" if declared.key?(name)

          declared[name] = entry
          content = read(file)
          skill = begin
            Folder.parse_skill(name, content)
          rescue ConfigurationError => e
            raise ConfigurationError, "#{file}: #{e.message}"
          end
          file == folder ? skill : skill.with(files: skill_files(folder))
        end
      end

      # Every file in a skill folder but its SKILL.md, by slash path relative to the folder.
      def skill_files(folder, prefix = "")
        inside(File.join(folder, prefix))
        Dir.children(File.join(folder, prefix)).sort.each_with_object({}) do |entry, files|
          next if skipped?(entry)

          relative = prefix.empty? ? entry : "#{prefix}/#{entry}"
          file = File.join(folder, relative)
          if File.directory?(file)
            files.merge!(skill_files(folder, relative))
          elsif relative != SKILL_FILE
            text = File.binread(inside(file) || file).force_encoding(Encoding::UTF_8)
            raise ConfigurationError, "#{file} is not text, and a skill brings only text files" unless text.valid_encoding?

            files[relative] = text
          end
        end
      end

      # Hidden files such as .DS_Store or an editor's lock file, and the __pycache__ running a
      # skill's Python scripts locally leaves, are not part of an agent.
      def skipped?(name)
        name.start_with?(".") || name == "__pycache__"
      end

      def load_knowledge
        root = File.join(@path, KNOWLEDGE_DIR)
        return [] unless File.exist?(root)
        raise ConfigurationError, "#{root} is not a directory" unless File.directory?(root)

        inside(root)
        declaration = File.join(root, URLS_FILE)
        Dir.glob("**/*", File::FNM_DOTMATCH, base: root).sort.filter_map do |relative|
          file = File.join(root, relative)
          next unless READABLE.include?(File.extname(relative).downcase)
          # Hidden files and folders and __pycache__ are left out, as in a skill folder.
          next if relative.split("/").any? { |part| skipped?(part) }
          next unless inside(file) && File.file?(file)
          # Only the declaration at the root is not a document; deeper, urls.yaml is prose.
          next if file == declaration

          text = read(file)
          Document.new(relative, text) unless text.strip.empty?
        end
      end

      # A bad url is refused here rather than when it is subscribed, since a directory that
      # cannot be turned into a knowledge base is worth hearing about before anything is
      # written.
      def load_urls
        file = File.join(@path, KNOWLEDGE_DIR, URLS_FILE)
        return [] unless inside(file) && File.file?(file)

        pages = Psych.safe_load(read(file), aliases: false) || []
        raise ConfigurationError, "#{file}: should be a list of pages" unless pages.is_a?(Array)

        pages.map { |page| Folder.page(page, file) }
      rescue Psych::Exception => e
        raise ConfigurationError, "#{file}: #{e.message}"
      end

      # Every .yaml and .yml file in simulations/, by file name, each a list. nil when there
      # is no simulations/, and empty when it holds none, since a sync tells the two apart. A
      # name two simulations share is refused, since a sync finds a simulation by its name.
      def load_simulations
        directory = File.join(@path, SIMULATIONS_DIR)
        return nil unless File.directory?(directory)

        inside(directory)
        named = {}
        Dir.children(directory).sort.flat_map do |entry|
          next [] if skipped?(entry)

          file = File.join(directory, entry)
          next [] unless %w[.yaml .yml].include?(File.extname(entry).downcase) && inside(file) && File.file?(file)

          listed = Psych.safe_load(read(file), aliases: false) || []
          raise ConfigurationError, "#{file}: should be a list of simulations" unless listed.is_a?(Array)

          listed.map do |each|
            simulation = Folder.simulation(each, file)
            if named.key?(simulation.name)
              raise ConfigurationError,
                    "#{file}: simulation #{simulation.name.inspect} is also declared in #{named[simulation.name]}"
            end

            named[simulation.name] = entry
            simulation
          end
        rescue Psych::Exception => e
          raise ConfigurationError, "#{file}: #{e.message}"
        end
      end

      # A page is a url on its own, or a mapping naming one alongside what it is. Unknown keys
      # are refused, so a misspelt one is reported rather than dropped.
      def self.page(entry, file)
        page =
          case entry
          when String then KnowledgeURL.new(url: entry)
          when Hash
            unknown = entry.keys.map(&:to_s) - PAGE_KEYS
            unless unknown.empty?
              raise ConfigurationError,
                    "#{file}: #{unknown.join(", ")} is not something a page says; #{PAGE_KEYS.join(", ")} are"
            end
            hours = entry["refresh_hours"]
            unless hours.nil? || (hours.is_a?(Integer) && hours >= 1)
              raise ConfigurationError, "#{file}: refresh_hours is how many hours between reads, so it is a " \
                                        "whole number of at least 1; leave it out for never"
            end

            KnowledgeURL.new(url: entry["url"].to_s, title: entry["title"].to_s,
                             description: entry["description"].to_s, refresh_hours: hours)
          else
            raise ConfigurationError, "#{file}: a page is a url, or a mapping naming one"
          end
        unless page.url.start_with?("http://", "https://")
          raise ConfigurationError, "#{file}: #{page.url.inspect} is not an http or https url"
        end

        page
      end

      # One entry of a simulations file. Unknown keys are refused, as in agent.yaml.
      def self.simulation(entry, file)
        raise ConfigurationError, "#{file}: a simulation is a mapping" unless entry.is_a?(Hash)

        entry = entry.transform_keys(&:to_s)
        unknown = entry.keys - SIMULATION_KEYS
        raise ConfigurationError, "#{file}: a simulation has no #{unknown.join(", ")}" unless unknown.empty?

        fields = {}
        entry.each do |key, value|
          next if value.nil?

          fields[key.to_sym] =
            case key
            when *SIMULATION_INTEGERS
              raise ConfigurationError, "#{file}: #{key} should be a whole number" unless value.is_a?(Integer)

              value
            when "tags"
              raise ConfigurationError, "#{file}: tags should be a mapping" unless value.is_a?(Hash)

              value.to_h { |name, label| [name.to_s, label.to_s] }
            else
              raise ConfigurationError, "#{file}: #{key} should be a string" if value.is_a?(Hash) || value.is_a?(Array)

              value.to_s
            end
        end

        name = fields[:name].to_s
        raise ConfigurationError, "#{file}: a simulation needs a name" if name.empty?
        raise ConfigurationError, "#{file}: simulation #{name.inspect} needs a scenario" if fields[:scenario].to_s.empty?
        if fields[:assertion].to_s.empty?
          raise ConfigurationError, "#{file}: simulation #{name.inspect} needs an assertion"
        end
        unless ["", "text", "audio"].include?(fields[:mode].to_s)
          raise ConfigurationError, "#{file}: simulation #{name.inspect} is text or audio, not #{fields[:mode].inspect}"
        end

        Simulation.new(**fields)
      end
    end
  end
end
