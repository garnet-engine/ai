require "json"
require "./blackboard"
require "./behavior_tree"

module Garnet::AI
  # One blackboard condition on a `StateTree` transition.
  record StateCondition, key : String, op : String, value : JSON::Any? = nil do
    def to_json_any : JSON::Any
      fields = {"key" => JSON::Any.new(key), "op" => JSON::Any.new(op)}
      value.try { |val| fields["value"] = val }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("StateCondition must be an object")
      new(obj["key"].as_s, obj["op"].as_s, obj["value"]?)
    end
  end

  record StateTransition, target : String, conditions : Array(StateCondition) = [] of StateCondition do
    def to_json_any : JSON::Any
      JSON::Any.new({
        "target"     => JSON::Any.new(target),
        "conditions" => JSON::Any.new(conditions.map(&.to_json_any)),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("StateTransition must be an object")
      conds = (obj["conditions"]?.try(&.as_a?) || [] of JSON::Any).map { |item| StateCondition.from_json_any(item) }
      new(obj["target"].as_s, conds)
    end
  end

  # One hierarchical state inside a `.statetree.json` HFSM.
  record StateDef,
    id : String,
    parent : String? = nil,
    enter_task : String? = nil,
    tick_task : String? = nil,
    exit_task : String? = nil,
    params : Hash(String, JSON::Any) = {} of String => JSON::Any,
    transitions : Array(StateTransition) = [] of StateTransition do
    def to_json_any : JSON::Any
      fields = {
        "id"          => JSON::Any.new(id),
        "transitions" => JSON::Any.new(transitions.map(&.to_json_any)),
      }
      parent.try { |str| fields["parent"] = JSON::Any.new(str) }
      enter_task.try { |str| fields["enter_task"] = JSON::Any.new(str) }
      tick_task.try { |str| fields["tick_task"] = JSON::Any.new(str) }
      exit_task.try { |str| fields["exit_task"] = JSON::Any.new(str) }
      fields["params"] = JSON::Any.new(params) unless params.empty?
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("StateDef must be an object")
      transitions = (obj["transitions"]?.try(&.as_a?) || [] of JSON::Any).map { |item| StateTransition.from_json_any(item) }
      new(
        id: obj["id"].as_s,
        parent: obj["parent"]?.try(&.as_s?),
        enter_task: obj["enter_task"]?.try(&.as_s?),
        tick_task: obj["tick_task"]?.try(&.as_s?),
        exit_task: obj["exit_task"]?.try(&.as_s?),
        params: obj["params"]?.try(&.as_h?) || {} of String => JSON::Any,
        transitions: transitions,
      )
    end
  end

  # Serializable Hierarchical Finite State Machine / State Tree (`.statetree.json`).
  class StateTree
    VERSION = 1

    getter name : String
    getter initial_state : String
    getter states : Hash(String, StateDef)

    def initialize(@name : String, @initial_state : String, states : Enumerable(StateDef))
      @states = {} of String => StateDef
      states.each do |state|
        raise ArgumentError.new("Duplicate state #{state.id}") if @states.has_key?(state.id)
        @states[state.id] = state
      end
      raise ArgumentError.new("Unknown initial state #{@initial_state}") unless @states.has_key?(@initial_state)
    end

    def ancestor_chain(state_id : String) : Array(String)
      chain = [] of String
      curr : String? = state_id
      while cid = curr
        chain << cid
        curr = @states[cid]?.try(&.parent)
      end
      chain.reverse!
    end

    def to_json_any : JSON::Any
      JSON::Any.new({
        "version"       => JSON::Any.new(VERSION.to_i64),
        "name"          => JSON::Any.new(@name),
        "initial_state" => JSON::Any.new(@initial_state),
        "states"        => JSON::Any.new(@states.values.map(&.to_json_any)),
      })
    end

    def to_json : String
      to_json_any.to_pretty_json + "\n"
    end

    def self.from_json(source : String | JSON::Any) : self
      tree = source.is_a?(String) ? JSON.parse(source) : source
      obj = tree.as_h? || raise ArgumentError.new("StateTree must be a JSON object")
      ver = obj["version"]?.try(&.as_i?) || raise ArgumentError.new("StateTree requires version")
      raise ArgumentError.new("Unsupported StateTree version #{ver}") unless ver == VERSION
      name = obj["name"]?.try(&.as_s?) || "state_tree"
      initial = obj["initial_state"].as_s
      states = obj["states"].as_a.map { |item| StateDef.from_json_any(item) }
      new(name, initial, states)
    end

    def self.load(source : Content::Source) : self
      from_json(source.open(&.gets_to_end))
    end
  end

  # Deterministic hierarchical State Tree runner with enter/tick/exit lifecycle.
  class StateTreeRunner
    getter tree : StateTree
    getter blackboard : Blackboard
    getter active_path = [] of String

    @tasks : TaskRegistry
    @started = false

    def initialize(@tree : StateTree, @tasks : TaskRegistry, @blackboard : Blackboard = Blackboard.new)
    end

    def current_state : String
      @active_path.last? || @tree.initial_state
    end

    def tick(dt : Float32) : Status
      enter_initial(dt) unless @started

      # Check transitions from leaf up through ancestors.
      @active_path.reverse_each do |state_id|
        state = @tree.states[state_id]
        if matched = state.transitions.find { |transition| transition.conditions.all? { |cond| @blackboard.matches?(cond.key, cond.op, cond.value) } }
          transition_to(matched.target, dt)
          break
        end
      end

      last_status = Status::Success
      @active_path.each do |state_id|
        state = @tree.states[state_id]
        if task_id = state.tick_task
          last_status = @tasks.run(task_id, TaskContext.new(@blackboard, dt, state.params))
        end
      end
      last_status
    end

    private def enter_initial(dt : Float32) : Nil
      @started = true
      @active_path = @tree.ancestor_chain(@tree.initial_state)
      @active_path.each do |state_id|
        state = @tree.states[state_id]
        if task_id = state.enter_task
          @tasks.run(task_id, TaskContext.new(@blackboard, dt, state.params))
        end
      end
    end

    private def transition_to(target_id : String, dt : Float32) : Nil
      next_path = @tree.ancestor_chain(target_id)
      common = 0
      while common < @active_path.size && common < next_path.size && @active_path[common] == next_path[common]
        common += 1
      end

      (@active_path.size - 1).downto(common) do |idx|
        state = @tree.states[@active_path[idx]]
        if task_id = state.exit_task
          @tasks.run(task_id, TaskContext.new(@blackboard, dt, state.params))
        end
      end

      (common...next_path.size).each do |idx|
        state = @tree.states[next_path[idx]]
        if task_id = state.enter_task
          @tasks.run(task_id, TaskContext.new(@blackboard, dt, state.params))
        end
      end
      @active_path = next_path
    end
  end
end
