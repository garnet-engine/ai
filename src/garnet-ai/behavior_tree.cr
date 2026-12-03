require "json"
require "./blackboard"

module Garnet::AI
  enum Status
    Success
    Failure
    Running
  end

  # Execution context passed to registered leaf tasks and services.
  struct TaskContext
    getter blackboard : Blackboard
    getter dt : Float32
    getter params : Hash(String, JSON::Any)

    def initialize(@blackboard : Blackboard, @dt : Float32, @params : Hash(String, JSON::Any))
    end
  end

  # Registry of code-defined leaf tasks and services invoked by `.bt.json` and
  # `.statetree.json` graphs (the no-compile behavior-graph tier).
  class TaskRegistry
    alias TaskProc = Proc(TaskContext, Status)

    @tasks = {} of String => TaskProc

    def register(id : String, &block : TaskContext -> Status) : self
      @tasks[id] = block
      self
    end

    def run(id : String, context : TaskContext) : Status
      task = @tasks[id]? || raise ArgumentError.new("Unknown AI task #{id}")
      task.call(context)
    end

    def has?(id : String) : Bool
      @tasks.has_key?(id)
    end
  end

  # One periodic service attached to a Behavior Tree node.
  record ServiceDef, task : String, interval : Float64 = 0.25,
    params : Hash(String, JSON::Any) = {} of String => JSON::Any do
    def to_json_any : JSON::Any
      JSON::Any.new({
        "task"     => JSON::Any.new(task),
        "interval" => JSON::Any.new(interval),
        "params"   => JSON::Any.new(params),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("ServiceDef must be an object")
      task = obj["task"]?.try(&.as_s?) || raise ArgumentError.new("ServiceDef requires task")
      interval = obj["interval"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 0.25
      params = obj["params"]?.try(&.as_h?) || {} of String => JSON::Any
      new(task, interval, params)
    end
  end

  # One node in a serializable `.bt.json` Behavior Tree.
  class BTNode
    getter id : String
    getter type : String
    getter children : Array(BTNode)
    getter services : Array(ServiceDef)
    getter task : String?
    getter params : Hash(String, JSON::Any)
    getter key : String?
    getter op : String?
    getter value : JSON::Any?
    getter count : Int32?
    getter seconds : Float64?
    getter policy : String?

    def initialize(@id : String, @type : String,
                   @children : Array(BTNode) = [] of BTNode,
                   @services : Array(ServiceDef) = [] of ServiceDef,
                   *, @task : String? = nil,
                   @params : Hash(String, JSON::Any) = {} of String => JSON::Any,
                   @key : String? = nil, @op : String? = nil, @value : JSON::Any? = nil,
                   @count : Int32? = nil, @seconds : Float64? = nil, @policy : String? = nil)
    end

    def to_json_any : JSON::Any
      fields = {
        "id"       => JSON::Any.new(@id),
        "type"     => JSON::Any.new(@type),
        "children" => JSON::Any.new(@children.map(&.to_json_any)),
      }
      fields["services"] = JSON::Any.new(@services.map(&.to_json_any)) unless @services.empty?
      @task.try { |name| fields["task"] = JSON::Any.new(name) }
      fields["params"] = JSON::Any.new(@params) unless @params.empty?
      @key.try { |str| fields["key"] = JSON::Any.new(str) }
      @op.try { |str| fields["op"] = JSON::Any.new(str) }
      @value.try { |val| fields["value"] = val }
      @count.try { |num| fields["count"] = JSON::Any.new(num.to_i64) }
      @seconds.try { |num| fields["seconds"] = JSON::Any.new(num) }
      @policy.try { |str| fields["policy"] = JSON::Any.new(str) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("BTNode must be an object")
      id = obj["id"]?.try(&.as_s?) || raise ArgumentError.new("BTNode requires id")
      type = obj["type"]?.try(&.as_s?) || raise ArgumentError.new("BTNode requires type")
      children = (obj["children"]?.try(&.as_a?) || [] of JSON::Any).map { |item| from_json_any(item) }
      services = (obj["services"]?.try(&.as_a?) || [] of JSON::Any).map { |item| ServiceDef.from_json_any(item) }
      new(
        id, type, children, services,
        task: obj["task"]?.try(&.as_s?),
        params: obj["params"]?.try(&.as_h?) || {} of String => JSON::Any,
        key: obj["key"]?.try(&.as_s?),
        op: obj["op"]?.try(&.as_s?),
        value: obj["value"]?,
        count: obj["count"]?.try(&.as_i?),
        seconds: obj["seconds"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) },
        policy: obj["policy"]?.try(&.as_s?),
      )
    end
  end

  # Serializable Behavior Tree asset (`.bt.json`).
  class BehaviorTree
    VERSION = 1

    getter name : String
    getter root : BTNode

    def initialize(@name : String, @root : BTNode)
      raise ArgumentError.new("BehaviorTree name cannot be empty") if @name.strip.empty?
    end

    def to_json_any : JSON::Any
      JSON::Any.new({
        "version" => JSON::Any.new(VERSION.to_i64),
        "name"    => JSON::Any.new(@name),
        "root"    => @root.to_json_any,
      })
    end

    def to_json : String
      to_json_any.to_pretty_json + "\n"
    end

    def self.from_json(source : String | JSON::Any) : self
      tree = source.is_a?(String) ? JSON.parse(source) : source
      obj = tree.as_h? || raise ArgumentError.new("BehaviorTree must be a JSON object")
      ver = obj["version"]?.try(&.as_i?) || raise ArgumentError.new("BehaviorTree requires version")
      raise ArgumentError.new("Unsupported BehaviorTree version #{ver}") unless ver == VERSION
      name = obj["name"]?.try(&.as_s?) || "behavior_tree"
      root = BTNode.from_json_any(obj["root"]? || raise ArgumentError.new("BehaviorTree requires root"))
      new(name, root)
    end

    def self.load(source : Content::Source) : self
      from_json(source.open(&.gets_to_end))
    end
  end

  # Stateful deterministic Behavior Tree runner with active-node tracking for
  # editor debug overlays.
  class BehaviorTreeRunner
    getter tree : BehaviorTree
    getter blackboard : Blackboard
    getter active_nodes = [] of String

    @tasks : TaskRegistry
    @wait_elapsed = {} of String => Float64
    @repeat_counts = {} of String => Int32
    @cooldowns = {} of String => Float64
    @service_timers = {} of String => Float64
    @clock = 0.0

    def initialize(@tree : BehaviorTree, @tasks : TaskRegistry, @blackboard : Blackboard = Blackboard.new)
    end

    def tick(dt : Float32) : Status
      @clock += dt.to_f64
      @active_nodes.clear
      eval_node(@tree.root, dt)
    end

    private def eval_node(node : BTNode, dt : Float32) : Status
      @active_nodes << node.id
      tick_services(node, dt)
      if status = eval_composite(node, dt)
        return status
      end
      if status = eval_decorator(node, dt)
        return status
      end
      eval_leaf(node, dt)
    end

    private def tick_services(node : BTNode, dt : Float32) : Nil
      node.services.each_with_index do |service, index|
        timer_key = "#{node.id}:svc:#{index}"
        elapsed = (@service_timers[timer_key]? || service.interval) + dt.to_f64
        if elapsed >= service.interval
          @service_timers[timer_key] = 0.0
          @tasks.run(service.task, TaskContext.new(@blackboard, dt, service.params))
        else
          @service_timers[timer_key] = elapsed
        end
      end
    end

    private def eval_composite(node : BTNode, dt : Float32) : Status?
      case node.type
      when "sequence"
        node.children.each do |child|
          status = eval_node(child, dt)
          return status unless status.success?
        end
        Status::Success
      when "selector"
        node.children.each do |child|
          status = eval_node(child, dt)
          return status unless status.failure?
        end
        Status::Failure
      when "parallel"
        eval_parallel(node, dt)
      end
    end

    private def eval_parallel(node : BTNode, dt : Float32) : Status
      successes = 0
      failures = 0
      node.children.each do |child|
        case eval_node(child, dt)
        when .success? then successes += 1
        when .failure? then failures += 1
        end
      end
      if node.policy == "require_one"
        return Status::Success if successes > 0
        return Status::Failure if failures == node.children.size
      else
        return Status::Failure if failures > 0
        return Status::Success if successes == node.children.size
      end
      Status::Running
    end

    private def eval_decorator(node : BTNode, dt : Float32) : Status?
      case node.type
      when "inverter"  then eval_inverter(node, dt)
      when "succeeder" then eval_succeeder(node, dt)
      when "condition" then eval_condition(node, dt)
      when "cooldown"  then eval_cooldown(node, dt)
      when "repeater"  then eval_repeater(node, dt)
      end
    end

    private def eval_inverter(node : BTNode, dt : Float32) : Status
      child = node.children.first? || return Status::Failure
      case eval_node(child, dt)
      when .success? then Status::Failure
      when .failure? then Status::Success
      else                Status::Running
      end
    end

    private def eval_succeeder(node : BTNode, dt : Float32) : Status
      child = node.children.first? || return Status::Success
      status = eval_node(child, dt)
      status.running? ? Status::Running : Status::Success
    end

    private def eval_condition(node : BTNode, dt : Float32) : Status
      key = node.key || return Status::Failure
      op = node.op || "eq"
      return Status::Failure unless @blackboard.matches?(key, op, node.value)
      child = node.children.first?
      child ? eval_node(child, dt) : Status::Success
    end

    private def eval_cooldown(node : BTNode, dt : Float32) : Status
      child = node.children.first? || return Status::Failure
      cooldown = node.seconds || 1.0
      if ready_at = @cooldowns[node.id]?
        return Status::Failure if @clock < ready_at
      end
      status = eval_node(child, dt)
      @cooldowns[node.id] = @clock + cooldown unless status.running?
      status
    end

    private def eval_repeater(node : BTNode, dt : Float32) : Status
      child = node.children.first? || return Status::Failure
      limit = node.count || 1
      done = @repeat_counts[node.id]? || 0
      status = eval_node(child, dt)
      return Status::Running if status.running?
      done += 1
      if done >= limit
        @repeat_counts[node.id] = 0
        Status::Success
      else
        @repeat_counts[node.id] = done
        Status::Running
      end
    end

    private def eval_leaf(node : BTNode, dt : Float32) : Status
      case node.type
      when "task"
        task_id = node.task || raise ArgumentError.new("Task node #{node.id} requires task")
        @tasks.run(task_id, TaskContext.new(@blackboard, dt, node.params))
      when "wait"
        target = node.seconds || 0.0
        elapsed = (@wait_elapsed[node.id]? || 0.0) + dt.to_f64
        if elapsed >= target
          @wait_elapsed[node.id] = 0.0
          Status::Success
        else
          @wait_elapsed[node.id] = elapsed
          Status::Running
        end
      when "set_blackboard"
        if (key = node.key) && (val = node.value)
          @blackboard.set_json(key, val)
          Status::Success
        else
          Status::Failure
        end
      else
        raise ArgumentError.new("Unknown BehaviorTree node type #{node.type}")
      end
    end
  end
end
