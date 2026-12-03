require "garnet-content"
require "garnet-math"
require "./garnet-ai/blackboard"
require "./garnet-ai/behavior_tree"
require "./garnet-ai/state_tree"

Garnet::Content::Importer.register(
  Garnet::Content::Importer.loader("behavior_tree", [".bt.json"], Garnet::AI::BehaviorTree))
Garnet::Content::Importer.register(
  Garnet::Content::Importer.loader("state_tree", [".statetree.json"], Garnet::AI::StateTree))
