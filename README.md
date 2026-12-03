# Garnet AI

`garnet-ai` provides data-driven AI decision runtimes and the no-compile
behavior-graph tier for Garnet:

- **`AI::Blackboard`:** typed key-value memory (`Bool | Int32 | Float64 | String | Vec3`) with condition evaluation.
- **`AI::BehaviorTree` (`.bt.json`):** composites (`sequence`, `selector`, `parallel`), decorators (`inverter`, `succeeder`, `condition`, `cooldown`, `repeater`), periodic `services`, built-in `wait`/`set_blackboard` leaves, and code-registered `TaskRegistry` leaf tasks with `active_nodes` debug tracking.
- **`AI::StateTree` (`.statetree.json`):** hierarchical state machine (HFSM) with enter/tick/exit lifecycle tasks and ancestor-aware transitions.
