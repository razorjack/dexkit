# frozen_string_literal: true

require "test_helper"

class TestKioskDefinition < Minitest::Test
  def open_op(name = :KioskDefOp, &block)
    define_operation(name) do
      authorize false
      prop? :note, String
      def perform = note
      class_eval(&block) if block
    end
  end

  def base_options
    { as: "the_item", visible: true, params: :all, serialize: :value, errors: {} }
  end

  # --- stance ---

  def test_undeclared_stance_rejected
    op = define_operation(:StancelessOp) { def perform = :done }

    error = assert_raises(ArgumentError) do
      op_class = op
      opts = base_options
      build_kiosk { operation(op_class, **opts) }
    end
    assert_match(/no\s+authorization stance/m, error.message)
    assert_match(/authorize false/, error.message)
  end

  def test_open_and_protected_stances_accepted
    open = open_op
    protected_op = define_operation(:ProtectedDefOp) do
      authorize { true }
      def perform = :done
    end

    kiosk = build_kiosk do
      operation(open, as: "a", visible: true, params: :all, serialize: :value, errors: {})
      operation(protected_op, as: "b", visible: true, params: :all, serialize: :value, errors: {})
    end

    assert_equal %w[a b], kiosk.items.map(&:name)
  end

  # --- naming ---

  def test_named_kiosk_requires_as
    op = open_op
    kiosk = define_kiosk(:NamedKiosk) {}

    error = assert_raises(ArgumentError) do
      opts = base_options.except(:as)
      kiosk.class_eval { operation(op, **opts) }
    end
    assert_match(/require as:/, error.message)
  end

  def test_anonymous_kiosk_derives_name
    op = open_op
    kiosk = build_kiosk do
      operation(op, visible: true, params: :all, serialize: :value, errors: {})
    end

    assert_equal ["kiosk_def_op"], kiosk.items.map(&:name)
  end

  def test_duplicate_external_names_raise
    op = open_op
    error = assert_raises(ArgumentError) do
      opts = base_options
      build_kiosk do
        operation(op, **opts)
        operation(op, **opts)
      end
    end
    assert_match(/already exposes "the_item"/, error.message)
  end

  # --- visibility declaration ---

  def test_visible_required
    op = open_op
    error = assert_raises(ArgumentError) do
      opts = base_options.except(:visible)
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/requires visible:/, error.message)
  end

  def test_visible_authorized_requires_targetless_declaration
    setup_test_database
    op = define_operation(:RecordOnlyOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      authorize :model, to: :update
      def perform = model.name
    end

    error = assert_raises(ArgumentError) do
      opts = base_options.merge(visible: :authorized)
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/targetless authorize declaration/, error.message)
  end

  def test_visible_authorized_rejected_for_queries
    setup_query_database
    query = define_query(:VisAuthQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    error = assert_raises(ArgumentError) do
      build_kiosk do
        query(query, as: "q", visible: :authorized, params: :all, serialize: :value,
          scope: -> { QueryUser.all })
      end
    end
    assert_match(/operations only/, error.message)
  end

  # --- params projection ---

  def test_context_mapped_props_excluded_unconditionally
    op = define_operation(:ContextProjOp) do
      authorize false
      prop :data, String
      prop? :tenant_id, Integer
      context :tenant_id
      def perform = data
    end

    error = assert_raises(ArgumentError) do
      opts = base_options.merge(params: %i[data tenant_id])
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/context-mapped prop\s+:tenant_id/m, error.message)

    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end
    refute_includes kiosk.items.first.params, :tenant_id
  end

  def test_undeclared_props_rejected
    op = open_op
    error = assert_raises(ArgumentError) do
      opts = base_options.merge(params: %i[nope])
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/undeclared prop\s+:nope/m, error.message)
  end

  def test_params_satisfiability
    op = define_operation(:RequiredPropOp) do
      authorize false
      prop :essential, String
      prop? :extra, String
      def perform = essential
    end

    error = assert_raises(ArgumentError) do
      opts = base_options.merge(params: %i[extra])
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/omits required prop\(s\)\s+:essential/m, error.message)
  end

  # --- refs ---

  def test_unscoped_refs_rejected_with_loud_escape_hatch
    setup_test_database
    op = define_operation(:UnscopedRefProjOp) do
      authorize false
      prop :model, _Ref(TestModel)
      def perform = model.name
    end

    error = assert_raises(ArgumentError) do
      opts = base_options
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/unscoped ref prop\s+:model/m, error.message)
    assert_match(/unscoped_refs: :allow/, error.message)

    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {},
        unscoped_refs: :allow)
    end
    assert_equal :allow, kiosk.items.first.unscoped_refs
  end

  def test_scoped_refs_accepted
    setup_test_database
    op = define_operation(:ScopedRefProjOp) do
      authorize false
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end

    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end
    assert_equal [:model], kiosk.items.first.params
  end

  # --- errors projection ---

  def test_errors_projection_validates_codes
    op = open_op { error :known }

    error = assert_raises(ArgumentError) do
      opts = base_options.merge(errors: { unknown_code: "?" })
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/unknown error code\s+:unknown_code/m, error.message)
  end

  def test_reserved_codes_collide_only_at_the_boundary
    # Internal operations may declare any codes they like...
    op = open_op { error :invalid_params, "internal use" }
    assert_includes op.contract.errors, :invalid_params

    # ...but projecting one through a kiosk collides.
    error = assert_raises(ArgumentError) do
      opts = base_options.merge(errors: { invalid_params: "internal use" })
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/reserved\s+protocol code/m, error.message)
  end

  def test_errors_all_requires_unambiguous_static_messages
    messageless = open_op(:MessagelessErrOp) { error :mystery }
    err = assert_raises(ArgumentError) do
      opts = base_options.merge(errors: :all)
      build_kiosk { operation(messageless, **opts) }
    end
    assert_match(/no static message/, err.message)

    documented = open_op(:DocumentedErrOp) { error :out_of_stock, "Out of stock" }
    kiosk = build_kiosk do
      operation(documented, as: "x", visible: true, params: :all, serialize: :value, errors: :all)
    end
    assert_equal({ out_of_stock: { message: "Out of stock" } }, kiosk.items.first.errors)
  end

  def test_kiosk_error_rejects_reserved_codes
    err = assert_raises(ArgumentError) do
      build_kiosk { error :not_authorized, "nope" }
    end
    assert_match(/reserved/, err.message)
  end

  # --- inheritance ---

  def test_items_inherit_override_and_remove
    op = open_op
    other = open_op(:KioskDefOtherOp)

    parent = build_kiosk do
      operation(op, as: "keep", visible: true, params: :all, serialize: :value, errors: {})
      operation(op, as: "gone", visible: true, params: :all, serialize: :value, errors: {})
    end

    child = Class.new(parent) do
      operation(other, as: "keep", visible: true, params: :all, serialize: :value, errors: {})
      remove "gone"
    end

    assert_equal ["keep"], child.items.map(&:name)
    assert_equal other, child.items.first.source
    # Parent unaffected.
    assert_equal %w[keep gone], parent.items.map(&:name)
  end

  def test_remove_unknown_name_raises
    error = assert_raises(ArgumentError) do
      build_kiosk { remove "phantom" }
    end
    assert_match(/no item with that\s+external name/m, error.message)
  end

  # --- queries ---

  def test_query_without_base_scope_block_rejected
    scopeless = build_query do
      prop? :role, String
      filter :role
    end

    error = assert_raises(ArgumentError) do
      build_kiosk do
        query(scopeless, as: "q", visible: true, params: :all, serialize: :value,
          scope: -> { QueryUser.all })
      end
    end
    assert_match(/has no\s+scope block/m, error.message)
  end

  def test_query_requires_scope
    setup_query_database
    query = define_query(:ScopelessQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    error = assert_raises(ArgumentError) do
      build_kiosk do
        query(query, as: "q", visible: true, params: :all, serialize: :value)
      end
    end
    assert_match(/requires scope:/, error.message)
  end

  def test_query_authorized_scope_requires_subject
    setup_query_database
    query = define_query(:SubjectlessQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    error = assert_raises(ArgumentError) do
      build_kiosk do
        query(query, as: "q", visible: true, params: :all, serialize: :value, scope: :authorized)
      end
    end
    assert_match(/explicit subject:/, error.message)
  end

  def test_query_only_sorts_validated
    setup_query_database
    query = define_query(:SortsProjQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
      sort :name
    end

    error = assert_raises(ArgumentError) do
      build_kiosk do
        query(query, as: "q", visible: true, params: :all, serialize: :value,
          scope: -> { QueryUser.all }, only_sorts: %i[email])
      end
    end
    assert_match(/unknown sort\s+:email/m, error.message)
  end

  def test_explain_true_adds_reserved_item
    op = open_op
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
      explain true
    end

    assert_includes kiosk._effective_items.keys, "explain"
  end

  def test_annotations_validated_json_safe
    op = open_op
    error = assert_raises(ArgumentError) do
      opts = base_options.merge(annotations: { at: Time.now })
      build_kiosk { operation(op, **opts) }
    end
    assert_match(/JSON-safe/, error.message)
  end

  def test_annotations_do_not_freeze_caller_strings
    op = open_op
    audience = +"agents"
    opts = base_options.merge(annotations: { audience: audience })
    kiosk = build_kiosk { operation(op, **opts) }

    refute audience.frozen?
    assert kiosk.items.first.annotations[:audience].frozen?
  end
end
