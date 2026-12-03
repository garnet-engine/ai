require "json"
require "garnet-math"

module Garnet::AI
  alias Vec3 = Garnet::Math::Vec3
  alias Value = Bool | Int32 | Float64 | String | Vec3

  # Typed key-value blackboard shared by Behavior Trees and State Trees.
  class Blackboard
    @values = {} of String => Value

    def []=(key : String, value : Value) : Value
      @values[key] = value
    end

    def []?(key : String) : Value?
      @values[key]?
    end

    def has?(key : String) : Bool
      @values.has_key?(key)
    end

    def delete(key : String) : Value?
      @values.delete(key)
    end

    def bool?(key : String) : Bool?
      @values[key]?.as?(Bool)
    end

    def int?(key : String) : Int32?
      @values[key]?.as?(Int32)
    end

    def float?(key : String) : Float64?
      val = @values[key]?
      val.as?(Float64) || val.as?(Int32).try(&.to_f64)
    end

    def string?(key : String) : String?
      @values[key]?.as?(String)
    end

    def vec3?(key : String) : Vec3?
      @values[key]?.as?(Vec3)
    end

    # Evaluates a declarative condition (`eq`, `neq`, `gt`, `gte`, `lt`, `lte`, `exists`)
    # against *key* and JSON *expected*.
    def matches?(key : String, op : String, expected : JSON::Any?) : Bool
      return has?(key) if op == "exists"
      return !has?(key) if op == "missing"
      actual = @values[key]?
      return false if actual.nil? || expected.nil?
      compare_value(actual, op, expected)
    end

    def set_json(key : String, raw : JSON::Any) : Nil
      bval = raw.as_bool?
      if !bval.nil?
        @values[key] = bval
      elsif ival = raw.as_i?
        @values[key] = ival
      elsif fval = raw.as_f?
        @values[key] = fval
      elsif sval = raw.as_s?
        @values[key] = sval
      elsif (arr = raw.as_a?) && arr.size == 3
        nums = arr.map { |item| (item.as_f? || item.as_i64.to_f64).to_f32 }
        @values[key] = Vec3.new(nums[0], nums[1], nums[2])
      end
    end

    private def compare_value(actual : Value, op : String, expected : JSON::Any) : Bool
      case actual
      when Bool
        rhs = expected.as_bool?
        return false if rhs.nil?
        op == "eq" ? (actual == rhs) : (actual != rhs)
      when String
        rhs = expected.as_s? || return false
        op == "eq" ? (actual == rhs) : (actual != rhs)
      when Int32, Float64
        rhs = expected.as_f? || expected.as_i64?.try(&.to_f64) || return false
        compare_numbers(actual.to_f64, op, rhs)
      else
        false
      end
    end

    private def compare_numbers(lhs : Float64, op : String, rhs : Float64) : Bool
      case op
      when "eq"  then (lhs - rhs).abs < 1e-6
      when "neq" then (lhs - rhs).abs >= 1e-6
      when "gt"  then lhs > rhs
      when "gte" then lhs >= rhs
      when "lt"  then lhs < rhs
      when "lte" then lhs <= rhs
      else            false
      end
    end
  end
end
