require "spec"
require "../src/garnet-ai"

describe Garnet::AI do
  it "runs a .bt.json Behavior Tree with composites, decorators, services, cooldowns, and active_nodes tracking" do
    bt = Garnet::AI::BehaviorTree.from_json(<<-JSON)
      {
        "version": 1,
        "name": "guard_ai",
        "root": {
          "id": "root",
          "type": "selector",
          "services": [{"task": "sense_enemy", "interval": 0.1}],
          "children": [
            {
              "id": "chase_branch",
              "type": "condition",
              "key": "enemy_visible",
              "op": "eq",
              "value": true,
              "children": [
                {
                  "id": "attack_seq",
                  "type": "sequence",
                  "children": [
                    {"id": "move_to", "type": "task", "task": "move_to_enemy"},
                    {
                      "id": "attack_cd",
                      "type": "cooldown",
                      "seconds": 0.5,
                      "children": [
                        {"id": "strike", "type": "task", "task": "attack"}
                      ]
                    }
                  ]
                }
              ]
            },
            {
              "id": "patrol_seq",
              "type": "sequence",
              "children": [
                {"id": "wait_post", "type": "wait", "seconds": 0.2},
                {"id": "patrol", "type": "task", "task": "patrol_step"}
              ]
            }
          ]
        }
      }
      JSON

    reloaded = Garnet::AI::BehaviorTree.from_json(bt.to_json)
    log = [] of String
    tasks = Garnet::AI::TaskRegistry.new
    tasks.register("sense_enemy") do |_ctx|
      log << "sense"
      Garnet::AI::Status::Success
    end
    tasks.register("move_to_enemy") do |_ctx|
      log << "move"
      Garnet::AI::Status::Success
    end
    tasks.register("attack") do |_ctx|
      log << "attack"
      Garnet::AI::Status::Success
    end
    tasks.register("patrol_step") do |_ctx|
      log << "patrol"
      Garnet::AI::Status::Success
    end

    bb = Garnet::AI::Blackboard.new
    bb["enemy_visible"] = false
    runner = Garnet::AI::BehaviorTreeRunner.new(reloaded, tasks, bb)

    # Patrol branch waits 0.2s then patrols.
    runner.tick(0.1_f32).should eq(Garnet::AI::Status::Running)
    runner.active_nodes.should contain("wait_post")
    runner.tick(0.15_f32).should eq(Garnet::AI::Status::Success)
    log.should contain("patrol")

    # Enemy spotted -> chases and attacks once, then cooldown blocks immediate second strike.
    bb["enemy_visible"] = true
    runner.tick(0.1_f32).should eq(Garnet::AI::Status::Success)
    log.count("attack").should eq(1)
    runner.tick(0.1_f32).should eq(Garnet::AI::Status::Running) # cooldown fails -> falls through to wait_post
    log.count("attack").should eq(1)
    runner.tick(0.6_f32).should eq(Garnet::AI::Status::Success)
    log.count("attack").should eq(2)
  end

  it "runs a hierarchical .statetree.json with enter, tick, and exit lifecycle" do
    st = Garnet::AI::StateTree.from_json(<<-JSON)
      {
        "version": 1,
        "name": "npc_hfsm",
        "initial_state": "idle",
        "states": [
          {"id": "alive", "tick_task": "alive_tick", "transitions": [{"target": "dead", "conditions": [{"key": "hp", "op": "lte", "value": 0}]}]},
          {"id": "idle", "parent": "alive", "enter_task": "enter_idle", "exit_task": "exit_idle", "transitions": [{"target": "combat", "conditions": [{"key": "alert", "op": "eq", "value": true}]}]},
          {"id": "combat", "parent": "alive", "enter_task": "enter_combat", "tick_task": "combat_tick"},
          {"id": "dead", "enter_task": "enter_dead"}
        ]
      }
      JSON

    reloaded = Garnet::AI::StateTree.from_json(st.to_json)
    trace = [] of String
    tasks = Garnet::AI::TaskRegistry.new
    %w[alive_tick enter_idle exit_idle enter_combat combat_tick enter_dead].each do |name|
      tasks.register(name) do |_ctx|
        trace << name
        Garnet::AI::Status::Success
      end
    end

    bb = Garnet::AI::Blackboard.new
    bb["hp"] = 10
    bb["alert"] = false
    runner = Garnet::AI::StateTreeRunner.new(reloaded, tasks, bb)

    runner.tick(0.1_f32)
    runner.active_path.should eq(["alive", "idle"])
    trace.should eq(["enter_idle", "alive_tick"])

    bb["alert"] = true
    runner.tick(0.1_f32)
    runner.active_path.should eq(["alive", "combat"])
    trace.should eq(["enter_idle", "alive_tick", "exit_idle", "enter_combat", "alive_tick", "combat_tick"])

    # Ancestor transition ("alive" -> "dead") fires when hp <= 0.
    bb["hp"] = 0
    runner.tick(0.1_f32)
    runner.active_path.should eq(["dead"])
    trace.last.should eq("enter_dead")
  end
end
