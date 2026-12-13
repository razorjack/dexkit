# frozen_string_literal: true

require "test_helper"

class TestActor < Minitest::Test
  class ApiKey
    attr_reader :id

    def initialize(id)
      @id = id
    end
  end

  class Robot
    def to_dex_actor
      { type: :robot, id: "r2d2", model: "astromech" }
    end
  end

  # --- Dex.with_actor / Dex.principal / Dex.actor ---

  def test_no_identity_by_default
    assert_nil Dex.principal
    assert_nil Dex.actor
  end

  def test_with_actor_installs_principal_and_descriptor
    key = ApiKey.new(42)

    Dex.with_actor(key) do
      assert_same key, Dex.principal
      assert_equal "test_actor/api_key", Dex.actor[:type]
      assert_equal "42", Dex.actor[:id]
    end

    assert_nil Dex.principal
    assert_nil Dex.actor
  end

  def test_with_actor_does_not_freeze_caller_strings
    label = +"Support"
    principal = { type: "staff", id: "7", label: label }

    Dex.with_actor(principal) do
      assert Dex.actor[:label].frozen?
      assert_equal "Support", Dex.actor[:label]
    end
    refute label.frozen?
  end

  def test_with_actor_nests_innermost_wins
    outer = ApiKey.new(1)
    inner = ApiKey.new(2)

    Dex.with_actor(outer) do
      Dex.with_actor(inner) do
        assert_same inner, Dex.principal
        assert_equal "2", Dex.actor[:id]
      end

      assert_same outer, Dex.principal
      assert_equal "1", Dex.actor[:id]
    end
  end

  def test_with_actor_nil_raises
    error = assert_raises(ArgumentError) { Dex.with_actor(nil) {} }

    assert_match(/requires a principal/, error.message)
  end

  def test_with_actor_pops_on_exception
    assert_raises(RuntimeError) do
      Dex.with_actor(ApiKey.new(1)) { raise "boom" }
    end

    assert_nil Dex.principal
  end

  # --- hash actors ---

  def test_hash_actor_canonicalized
    Dex.with_actor({ type: :user, id: 42 }) do
      assert_equal "user", Dex.actor[:type]
      assert_equal "42", Dex.actor[:id]
    end
  end

  def test_hash_actor_canonical_copy_is_both_views
    Dex.with_actor({ type: :user, id: 1 }) do
      assert_same Dex.principal, Dex.actor
      assert Dex.actor.frozen?
    end
  end

  def test_hash_actor_mutation_after_install_has_no_effect
    hash = { type: :user, id: 1, role: "viewer" }

    Dex.with_actor(hash) do
      hash[:role] = "admin"
      hash[:id] = 999

      assert_equal "viewer", Dex.actor[:role]
      assert_equal "1", Dex.actor[:id]
    end
  end

  def test_descriptor_is_deep_frozen
    Dex.with_actor({ type: :user, id: 1, tags: ["a"] }) do
      assert_raises(FrozenError) { Dex.actor[:tags] << "b" }
    end
  end

  def test_hash_actor_requires_type
    error = assert_raises(ArgumentError) { Dex.with_actor({ id: 1 }) {} }

    assert_match(/non-blank :type/, error.message)
  end

  def test_hash_actor_rejects_blank_type
    error = assert_raises(ArgumentError) { Dex.with_actor({ type: "  " }) {} }

    assert_match(/non-blank :type/, error.message)
  end

  def test_hash_actor_rejects_unsafe_values
    error = assert_raises(ArgumentError) do
      Dex.with_actor({ type: :user, id: 1, seen_at: Time.now }) {}
    end

    assert_match(/JSON-safe/, error.message)
    assert_match(/seen_at/, error.message)
  end

  def test_hash_actor_without_id_is_allowed
    Dex.with_actor({ type: :webhook, source: "stripe" }) do
      assert_equal "webhook", Dex.actor[:type]
      assert_nil Dex.actor[:id]
      assert_equal "stripe", Dex.actor[:source]
    end
  end

  # --- extra metadata ---

  def test_extra_merges_into_descriptor
    Dex.with_actor(ApiKey.new(5), on_behalf_of: 42) do
      assert_equal 42, Dex.actor[:on_behalf_of]
    end
  end

  def test_extra_cannot_override_type_or_id
    error = assert_raises(ArgumentError) do
      Dex.with_actor(ApiKey.new(5), type: "admin") {}
    end

    assert_match(/cannot override :type/, error.message)
  end

  def test_string_keyed_extra_cannot_forge_identity
    error = assert_raises(ArgumentError) do
      Dex.with_actor(ApiKey.new(5), **{ "type" => "admin", "id" => "999" }) {}
    end

    assert_match(/cannot override :type, :id/, error.message)
  end

  def test_extra_rejects_unsafe_values
    error = assert_raises(ArgumentError) do
      Dex.with_actor(ApiKey.new(5), key: Object.new) {}
    end

    assert_match(/JSON-safe/, error.message)
  end

  # --- descriptor derivation from objects ---

  def test_derivation_underscores_namespaced_class
    Dex.with_actor(ApiKey.new(7)) do
      assert_equal "test_actor/api_key", Dex.actor[:type]
    end
  end

  def test_anonymous_class_requires_to_dex_actor
    principal = Class.new { def id = 1 }.new
    error = assert_raises(ArgumentError) { Dex.with_actor(principal) {} }

    assert_match(/anonymous class/, error.message)
    assert_match(/to_dex_actor/, error.message)
  end

  def test_object_without_id_requires_to_dex_actor
    error = assert_raises(ArgumentError) { Dex.with_actor(Object.new) {} }

    assert_match(/does not respond to #id/, error.message)
    assert_match(/to_dex_actor/, error.message)
  end

  def test_blank_id_rejected
    error = assert_raises(ArgumentError) { Dex.with_actor(ApiKey.new("   ")) {} }

    assert_match(/non-blank id/, error.message)
  end

  def test_nil_id_rejected
    error = assert_raises(ArgumentError) { Dex.with_actor(ApiKey.new(nil)) {} }

    assert_match(/to_dex_actor/, error.message)
  end

  def test_non_serializable_id_rejected
    error = assert_raises(ArgumentError) { Dex.with_actor(ApiKey.new([1, 2])) {} }

    assert_match(/String, Symbol, or Integer/, error.message)
  end

  # --- to_dex_actor ---

  def test_to_dex_actor_takes_precedence
    robot = Robot.new

    Dex.with_actor(robot) do
      assert_same robot, Dex.principal
      assert_equal "robot", Dex.actor[:type]
      assert_equal "r2d2", Dex.actor[:id]
      assert_equal "astromech", Dex.actor[:model]
    end
  end

  def test_to_dex_actor_must_return_hash
    principal = Class.new { def to_dex_actor = "nope" }.new
    error = assert_raises(ArgumentError) { Dex.with_actor(principal) {} }

    assert_match(/to_dex_actor must be a Hash/, error.message)
  end

  def test_to_dex_actor_requires_type
    principal = Class.new { def to_dex_actor = { id: 1 } }.new
    error = assert_raises(ArgumentError) { Dex.with_actor(principal) {} }

    assert_match(/non-blank :type/, error.message)
  end

  def test_to_dex_actor_rejects_unsafe_values
    principal = Class.new { def to_dex_actor = { type: :bot, token: Object.new } }.new
    error = assert_raises(ArgumentError) { Dex.with_actor(principal) {} }

    assert_match(/JSON-safe/, error.message)
  end

  # --- Dex.system ---

  def test_system_without_name
    assert_equal({ type: "system" }, Dex.system)
    assert Dex.system.frozen?
  end

  def test_system_with_name
    assert_equal({ type: "system", id: "nightly_cleanup" }, Dex.system("nightly_cleanup"))
  end

  def test_system_with_symbol_name
    assert_equal({ type: "system", id: "reindex" }, Dex.system(:reindex))
  end

  def test_system_with_blank_name_raises
    assert_raises(ArgumentError) { Dex.system("  ") }
  end

  def test_system_usable_as_actor
    Dex.with_actor(Dex.system("payroll")) do
      assert_equal "system", Dex.actor[:type]
      assert_equal "payroll", Dex.actor[:id]
    end
  end

  # --- trace mirroring ---

  def test_trace_started_inside_with_actor_captures_actor_frame
    Dex.with_actor({ type: :user, id: 7 }) do
      Dex::Trace.start do
        assert_equal "user", Dex::Trace.initiator.actor_type
        assert_equal "7", Dex::Trace.initiator.id
      end
    end
  end

  def test_with_actor_inside_active_trace_pushes_frame
    Dex::Trace.start do
      assert_nil Dex::Trace.initiator

      Dex.with_actor({ type: :user, id: 7 }) do
        assert_equal "user", Dex::Trace.current_actor.actor_type
      end

      assert_nil Dex::Trace.current_actor
    end
  end

  def test_initiator_and_current_actor_under_nesting
    Dex.with_actor({ type: :user, id: 1 }) do
      Dex::Trace.start do
        Dex.with_actor({ type: :admin, id: 2 }) do
          assert_equal "user", Dex::Trace.initiator.actor_type
          assert_equal "admin", Dex::Trace.current_actor.actor_type
        end
      end
    end
  end

  def test_auto_started_trace_captures_identity_stack
    seen = nil
    op = define_operation(:IdentitySeedOp) do
      define_method(:perform) do
        seen = Dex::Trace.initiator
      end
    end

    Dex.with_actor({ type: :user, id: 9 }) { op.call! }

    assert_equal "user", seen.actor_type
    assert_equal "9", seen.id
  end

  # --- history is not authority ---

  def test_trace_restore_does_not_install_identity
    dumped = Dex.with_actor({ type: :user, id: 7 }) do
      Dex::Trace.start { Dex::Trace.dump }
    end

    Dex::Trace.restore(dumped) do
      assert_equal "user", Dex::Trace.current_actor.actor_type
      assert_nil Dex.principal
      assert_nil Dex.actor
    end
  end

  # --- operation readers ---

  def test_operation_reads_principal_and_actor
    seen = nil
    op = define_operation(:IdentityReaderOp) do
      define_method(:perform) do
        seen = { principal: principal, actor: actor }
      end
    end

    key = ApiKey.new(3)
    Dex.with_actor(key) { op.call! }

    assert_same key, seen[:principal]
    assert_equal "3", seen[:actor][:id]
  end

  def test_principal_and_actor_are_reserved_prop_names
    %i[principal actor].each do |name|
      error = assert_raises(ArgumentError) do
        define_operation(:"ReservedIdentity#{name.capitalize}Op") do
          prop name, String
        end
      end

      assert_match(/reserved/, error.message)
    end
  end
end
