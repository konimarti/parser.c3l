module c3::parser::shape_stmt @test;

import c3::parser;
import c3::parser::invariants;
import std::collections::list;

fn void if_and_while_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { if (x) { y; } else { z; } while (x) y; while (String? line = io::treadline(stream), @catch(line) != io::EOF) consume(line); }");
	defer r.free();
	NodeId if_id = parser::NONE;
	bool while_seen = false;
	bool optional_condition_decl = false;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == IF) if_id = i;
		if (r.ast.kind(i) == WHILE) while_seen = true;
		if (r.ast.kind(i) == VAR_DECL && r.ast.kind(r.ast.node(i).lhs) == TYPE_OPTIONAL) optional_condition_decl = true;
	}
	assert(if_id != parser::NONE && r.ast.children(if_id).len == 3, "if has condition, then, else slots");
	assert(while_seen, "while node is present");
	assert(optional_condition_decl, "optional-typed condition declaration is represented");
	assert(!r.has_errors(), "valid control flow parses cleanly");
}

fn void try_unwrap_declarations_and_compile_time_type_comparisons()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { if (try Object* global = maybe()) ; while (try String rv = next()) ; $if true: if ($Type != Other) ; $endif }");
	defer r.free();
	assert(!r.has_errors(), "typed try unwrap declarations and type comparisons parse in conditions: %s", r.errors.len() ? r.errors[0].msg : "none");
	bool declared = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == TRY_EXPR && r.ast.kind(r.ast.node(i).lhs) == VAR_DECL) declared = true;
	assert(declared, "try unwrap declaration is represented as a TRY_EXPR around a typed local");
}

fn void for_and_foreach_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { for (i = 0; i < 3; i++) x; foreach (item : items) x; foreach_r (item : items) x; }");
	defer r.free();
	bool for_seen = false; bool each_seen = false; bool reverse_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == FOR) { for_seen = true; assert(r.ast.children(i).len == 4, "for has four fixed child slots"); }
		if (r.ast.kind(i) == FOREACH) each_seen = true;
		if (r.ast.kind(i) == FOREACH_R) reverse_seen = true;
	}
	assert(for_seen && each_seen && reverse_seen, "all loop forms are represented");
}

fn void switch_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { switch (x) @jump { case 1: y; default: z; } }");
	defer r.free();
	bool switch_seen = false; bool case_seen = false; bool default_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == SWITCH) { switch_seen = true; assert(r.ast.children(i).len == 3, "switch has subject then two arms"); }
		if (r.ast.kind(i) == CASE) { case_seen = true; assert(r.ast.node(i).rhs != parser::NONE, "case carries its body"); }
		if (r.ast.kind(i) == DEFAULT) { default_seen = true; assert(r.ast.node(i).lhs != parser::NONE, "default carries its body"); }
	}
	assert(switch_seen && case_seen && default_seen, "switch arms are represented");
	assert(!r.has_errors(), "switch attributes between subject and body parse cleanly");
}

fn void defer_and_assert_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { defer cleanup(); defer catch(err) recover(); assert (x, y); }");
	defer r.free();
	bool defer_seen = false; bool assert_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == DEFER) defer_seen = true; if (r.ast.kind(i) == ASSERT) assert_seen = true; }
	assert(defer_seen && assert_seen, "defer and assert are represented");
}

fn void cast_expression_defer_is_not_catch()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { defer (void)process.destroy(); }");
	defer r.free();
	assert(!r.has_errors(), "parenthesized cast expression after defer parses cleanly");
	bool defer_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == DEFER) defer_seen = true;
	assert(defer_seen, "cast expression is retained as defer body");
}

fn void expression_prefixes_are_accepted_in_statement_position()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { @pool() { x; }; }");
	defer r.free();
	assert(!r.has_errors(), "attribute expression prefixes are valid statement starts: %s", r.errors.len() ? r.errors[0].msg : "none");
}

fn void repeated_typed_for_initializers()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { for (sz i = size, sz k = size; k > 0; k = i) x; }");
	defer r.free();
	assert(!r.has_errors(), "each comma-separated for initializer may declare its own type");
	bool for_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == FOR) for_seen = true;
	assert(for_seen, "for initializer list is retained in the for node");
}

fn void compile_time_switch_accepts_boolean_case_expression()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $switch: $case $feat(LINUX) || $feat(BSD): x; $default: y; $endswitch $switch TypeElement::kind: $case STRUCT: x; $endswitch }");
	defer r.free();
	assert(!r.has_errors(), "compile-time switch accepts a full constant expression in a case arm");
	bool switch_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == CT_SWITCH) switch_seen = true;
	assert(switch_seen, "compile-time switch is represented structurally");
}

fn void declarations_and_return_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { var item = value; int count = 1; int $generated @noinit; String[1] $ext = { \"x\" }; $Typeof(instance.h[0])[16] m, v; const int LIMIT = 3; static int cached; custom::Type pathValue; $Type* ptrValue = value; int::max; return count; }");
	defer r.free();
	bool vars = false; bool returned = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == VAR_DECL) vars = true; if (r.ast.kind(i) == RETURN) returned = true; }
	assert(vars && returned, "local declarations and return are represented");
	assert(!r.has_errors(), "valid declarations and return parse cleanly");
}

fn void qualified_generic_types_and_static_method_expressions()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { ref::Ref{Pair} r = ref::wrap(p); mem::volatile::Volatile{int}* v = source; mem::alignment::UnalignedRef{int, 1} unaligned = source; CFType.release(node.mon.mode.src); }");
	defer r.free();
	assert(!r.has_errors(), "generic qualified local types and type static-method calls are disambiguated: %s", r.errors.len() ? r.errors[0].msg : "none");
	bool ref_decl = false; bool volatile_ptr = false; bool static_call = false;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == VAR_DECL && r.ast.kind(r.ast.node(i).lhs) == TYPE_GENERIC) ref_decl = true;
		if (r.ast.kind(i) == VAR_DECL && r.ast.kind(r.ast.node(i).lhs) == TYPE_PTR) volatile_ptr = true;
		if (r.ast.kind(i) == EXPR_STMT) static_call = true;
	}
	assert(ref_decl && volatile_ptr && static_call, "both declaration suffix shapes and the call expression are retained");
}

fn void compile_time_pointer_type_local_declaration()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $Type* value = source; }");
	defer r.free();
	bool found = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == VAR_DECL) found = true;
	assert(found, "$Type* name = expr is parsed as a local declaration");
	assert(!r.has_errors(), "compile-time pointer type local parses cleanly");
}

fn void compile_time_type_values_use_general_expressions()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { var $Type = true ??? $Typeof(value) : $Typeof(*value); $Type = true ??? $Typeof(value) : $Typeof(*value); }");
	defer r.free();
	assert(!r.has_errors(), "compile-time type variables accept ternary expression initializers and assignments: %s", r.errors.len() ? r.errors[0].msg : "none");
	bool var_ternary = false; bool assign_ternary = false;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == VAR_DECL && r.ast.kind(r.ast.node(i).rhs) == TERNARY) var_ternary = true;
		if (r.ast.kind(i) == CT_EXPAND)
		{
			NodeId[] kids = r.ast.children(i);
			assign_ternary = kids.len == 1 && r.ast.kind(kids[0]) == TERNARY;
		}
	}
	assert(var_ternary && assign_ternary, "compile-time type values preserve their expression child shapes");
}

fn void compile_time_identifier_expression_statement()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { var $v = 8; $v |= $v >> 1; }");
	defer r.free();
	assert(!r.has_errors(), "a compile-time identifier can start an expression statement");
	bool assignment = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == ASSIGN) assignment = true;
	assert(assignment, "compile-time identifier assignment is represented");
}

fn void inferred_var_attributes_parse_before_initializer()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { var square @safeinfer = delta.length_sq(); }");
	defer r.free();
	assert(!r.has_errors(), "plain inferred locals accept attributes before their initializer");
	bool found = false;
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == VAR_DECL) found = true;
	assert(found, "attributed inferred local remains a VAR_DECL");
}

fn void label_and_jump_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { LOOP: while (x) { break LOOP; continue; } }");
	defer r.free();
	bool label_seen = false; bool break_seen = false; bool continue_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == LABEL) label_seen = true; if (r.ast.kind(i) == BREAK) break_seen = true; if (r.ast.kind(i) == CONTINUE) continue_seen = true; }
	assert(label_seen && break_seen && continue_seen, "labels and jump statements are represented");
}

fn void compile_time_if_and_for_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $if true: x; $else y; $endif $for var $i = 0; $i < 2; $i++: x; $endfor $for int $j = 0; $j < 2; $j++: x; $endfor }");
	defer r.free();
	bool if_seen = false; bool for_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == CT_IF) if_seen = true; if (r.ast.kind(i) == CT_FOR) for_seen = true; }
	assert(if_seen && for_seen, "compile-time if and for are structural nodes");
	assert(!r.has_errors(), "compile-time var and typed for clauses parse cleanly");
}

fn void compile_time_switch_and_foreach_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $switch T: $case 1..5: x; $default: y; $endswitch $foreach $item: items: x; $endforeach }");
	defer r.free();
	bool switch_seen = false; bool foreach_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == CT_SWITCH) switch_seen = true; if (r.ast.kind(i) == CT_FOREACH) foreach_seen = true; }
	assert(switch_seen && foreach_seen, "compile-time switch and foreach are structural nodes");
	assert(!r.has_errors(), "compile-time range arms parse cleanly: %s", r.errors.len() ? r.errors[0].msg : "none");
}

fn void empty_compile_time_branch_keeps_spans_nested()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $if true: $else $endif }");
	defer r.free();
	Report rep = invariants::check(&r);
	assert(rep.spans_nest, "empty compile-time branch block remains within its parent span: %s", rep.detail);
}

fn void compile_time_line_and_type_forms()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $echo true; $assert true; $error \"bad\"; $expand foo; $Type = int; }");
	defer r.free();
	bool echo_seen = false; bool assert_seen = false; bool error_seen = false; bool expand_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == CT_ECHO_DECL) echo_seen = true; if (r.ast.kind(i) == CT_ASSERT_DECL) assert_seen = true; if (r.ast.kind(i) == CT_ERROR_DECL) error_seen = true; if (r.ast.kind(i) == CT_EXPAND) expand_seen = true; }
	assert(echo_seen && assert_seen && error_seen && expand_seen, "compile-time line forms are represented");
}

fn void asm_and_do_shapes()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { asm { nop; } do { x; } while (again); }");
	defer r.free();
	bool asm_seen = false; bool do_seen = false;
	for (NodeId i = 1; i < r.ast.len(); i++) { if (r.ast.kind(i) == ASM_BLOCK) asm_seen = true; if (r.ast.kind(i) == DO) do_seen = true; }
	assert(asm_seen && do_seen, "asm and do nodes are represented");
}

fn void malformed_statement_recovery_returns_tree()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { if ( ) { ; for (x; ; ) { } foreach (: xs) ; switch (x) { case : ; } }");
	defer r.free();
	assert(r.ast.root != parser::NONE, "malformed statements still yield a tree");
	assert(r.has_errors(), "malformed statements report parse errors");
}

fn void unterminated_compile_time_region_recovers()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { $if true: x;");
	defer r.free();
	assert(r.ast.root != parser::NONE, "unterminated region still yields a tree");
	assert(r.has_errors(), "unterminated region reports a parse error");
}

fn void unterminated_compile_time_bodies_keep_eof_spans_valid()
{
	String[4] sources = {
		"module demo; fn void f() { $for var $i = 0; $i < 2; $i++: if (true)",
		"module demo; fn void f() { $if true: if (true)",
		"module demo; fn void f() { $foreach $item: items: if (true)",
		"module demo; fn void f() { $switch x: $case 1: if (true)",
	};
	foreach (src : sources)
	{
		ParseResult r = parser::parse(mem, src);
		defer r.free(); // c3vet:ignore
		assert(r.has_errors(), "missing terminators are reported");
		Report rep = invariants::check(&r);
		assert(rep.edges_valid && rep.spans_nest, "EOF recovery keeps statement spans valid: %s", rep.detail);
	}
}

<* Parse and require a clean tree: every node once, siblings disjoint and in order. *>
macro ParseResult parse_tree(String src) @local
{
	ParseResult r = parser::parse(mem, src);
	assert(!r.has_errors(), "%s: %s", src, r.errors.len() ? r.errors[0].msg : "lex");
	Report rep = invariants::check(&r);
	assert(rep.shape_ok(), "%s: %s", src, rep.detail);
	return r;
}

<* The ids of every node of `kind`, in creation order. *>
macro NodeId[] of_kind(ParseResult* r, parser::NodeKind kind) @local
{
	List{NodeId} out;
	out.tinit();
	for (NodeId i = 1; i < r.ast.len(); i++) if (r.ast.kind(i) == kind) out.push(i);
	return out.to_tarray();
}

macro String text_of(ParseResult* r, uint tok) @local => r.toks.text_at(tok);

fn void every_declarator_is_a_statement()
{
	String[*] storage = { "", "static ", "tlocal " };
	foreach (prefix : storage)
	{
		ParseResult r = parse_tree(string::tformat("fn void f() { %sint a = 1, b, c = 3; }", prefix));
		defer r.free();
		NodeId body = r.ast.node(r.ast.children(r.ast.root)[0]).rhs;
		NodeId[] stmts = r.ast.children(body);
		assert(stmts.len == 3, "three VAR_DECL statements, got %d", stmts.len);
		assert(r.ast.kind(r.ast.node(stmts[0]).lhs) == TYPE_BASE, "the first declarator carries the type");
		assert(r.ast.node(stmts[1]).lhs == parser::NONE && r.ast.node(stmts[2]).lhs == parser::NONE,
			"later declarators have none");
		assert(text_of(&r, r.ast.node(stmts[1]).first_tok) == "b", "and start at their name");
		assert(r.ast.node(stmts[2]).rhs != parser::NONE, "each keeps its initializer");
		assert(text_of(&r, r.ast.node(stmts[2]).last_tok) == ";", "the last one ends with the ';'");
	}
	// A declaration that is a statement on its own still holds every declarator.
	ParseResult r = parse_tree("fn void f() { defer int a, b; }");
	defer r.free();
	NodeId defer_id = of_kind(&r, DEFER)[0];
	assert(r.ast.children(r.ast.node(defer_id).lhs).len == 2, "both sit in a brace-less BLOCK");
}

fn void for_clauses_and_case_ranges_keep_every_expression()
{
	ParseResult r = parse_tree(
		"fn void f() { for (int i = 0, j = 1; i < 2; i++, j++, k++) {} $for var $a = 0, $b = 1; $a; $a++, $b++: $endfor switch (b) { case 1..3: break; default: break; } }");
	defer r.free();
	assert(of_kind(&r, POSTFIX).len == 5, "all five increments are in the tree");
	NodeId inc = r.ast.children(of_kind(&r, FOR)[0])[2];
	assert(r.ast.kind(inc) == BINARY && text_of(&r, r.ast.node(inc).tok) == ",", "increments form a comma BINARY");
	NodeId ct_init = r.ast.children(of_kind(&r, CT_FOR)[0])[0];
	assert(r.ast.kind(ct_init) == BINARY, "as do $for clauses");
	NodeId label = r.ast.node(of_kind(&r, CASE)[0]).lhs;
	assert(r.ast.kind(label) == RANGE && text_of(&r, r.ast.node(label).tok) == "..", "case range is a RANGE");
}

fn void a_case_label_is_an_expression()
{
	ParseResult r = parse_tree("fn void f() { switch (x) { case Foo.A: break; case Bar.B..Bar.C: break; case int: break; } }");
	r.free();
}

fn void try_wraps_its_binding()
{
	String[*] sources = { "if (try int v = g()) {}", "if (try v = g()) {}", "if (catch e = g()) {}", "while (try String s = n()) {}" };
	foreach (source : sources)
	{
		ParseResult r = parse_tree(string::tformat("fn void f() { %s }", source));
		defer r.free();
		NodeId[] unwraps = of_kind(&r, source.contains("catch") ? parser::NodeKind.CATCH_EXPR : parser::NodeKind.TRY_EXPR);
		assert(unwraps.len == 1, "%s: one unwrap", source);
		NodeId binding = r.ast.node(unwraps[0]).lhs;
		assert(r.ast.kind(binding) == VAR_DECL && r.ast.node(binding).rhs != parser::NONE,
			"%s: the unwrap wraps a VAR_DECL with the value", source);
	}
	// A type that turns out not to declare anything starts an ordinary expression.
	ParseResult r = parse_tree("fn void f() { if (try Foo.bar()) {} if (try int::max) {} }");
	r.free();
}

fn void labels_attributes_and_underlying_types_leave_no_orphans()
{
	ParseResult a = parse_tree("fn void f() { var x @align(16) = 1; if L: (x) {} while M: (x) {} for N: (;;) {} switch O: (x) {} foreach P: (v : x) {} do Q: {}; }");
	a.free();
	ParseResult r = parse_tree("enum Ee (Iface) : int @private { A } constdef Cc : inline short { B }");
	r.free();
	ParseResult e = parse_tree("enum Ee : int { A }");
	defer e.free();
	NodeId[] kids = e.ast.children(of_kind(&e, ENUM_DECL)[0]);
	assert(e.ast.kind(kids[0]) == TYPE_BASE, "the underlying type is the enum's child");
}

<* The number of nodes of `kind` that a walk from the root reaches. *>
macro int reachable(ParseResult* r, parser::NodeKind kind) @local
{
	int n = 0;
	List{NodeId} todo;
	todo.tinit();
	todo.push(r.ast.root);
	while (todo.len())
	{
		NodeId id = todo.pop()!!;
		if (r.ast.kind(id) == kind) n++;
		foreach (kid : parser::child_ids(&r.ast, id)) todo.push(kid);
	}
	return n;
}

fn void a_broken_function_header_keeps_its_body()
{
	ParseResult r = parser::parse(mem, "module t;\nfn void main() x { main(); }\n{ main(); }\n");
	defer r.free();
	assert(r.has_errors(), "reported");
	Report rep = invariants::check(&r);
	assert(rep.shape_ok(), "%s", rep.detail);
	assert(reachable(&r, CALL) == 2, "both calls stay in the tree, got %d", reachable(&r, CALL));
	NodeId fn_decl = r.ast.children(r.ast.root)[1];
	assert(r.ast.kind(fn_decl) == FN_DECL && r.ast.kind(r.ast.node(fn_decl).rhs) == BLOCK,
		"the function keeps its body");
}

fn void error_nodes_keep_what_was_parsed()
{
	String[*] sources = {
		"{ x = 1; }", "fn void f() { int a = g() h(); }", "fn void f() { return g() }",
		"fn void f() { x = g() { y = 2; } }", "struct Sx { int a b; struct { x = 1; } }",
		"garbage here { x = 1; } fn void g() {}", "fn void f() { var = { x = 1; } }",
	};
	foreach (source : sources)
	{
		ParseResult r = parser::parse(mem, source);
		defer r.free();
		assert(r.has_errors(), "%s: reported", source);
		Report rep = invariants::check(&r);
		assert(rep.shape_ok(), "%s: %s", source, rep.detail);
	}
	ParseResult r = parser::parse(mem, "{ x = 1; if (a) { y(); } }");
	defer r.free();
	assert(reachable(&r, ASSIGN) == 1 && reachable(&r, CALL) == 1, "a stray block keeps its statements");
	assert(r.errors.len() == 1, "one diagnostic for one recovery, got %d", r.errors.len());
	ParseResult partial = parser::parse(mem, "fn void f() { int a = g() h(); }");
	defer partial.free();
	assert(reachable(&partial, CALL) >= 1, "the initializer parsed before the error stays in the tree");
}

fn void ct_switch_reads_type_properties()
{
	ParseResult r = parse_tree("fn void f() { $switch int[]::size: $case 4: int x; $default: $endswitch $switch Foo*::kind: $case int*: $case Foo[2]: $case char[<2>]::size: $endswitch $switch char[<2>]::size: $endswitch $switch $Typeof(x)[]::kind: $endswitch }");
	defer r.free();
	assert(of_kind(&r, CT_SWITCH).len == 4, "four switches");
	assert(r.ast.kind(r.ast.children(of_kind(&r, CT_SWITCH)[0])[0]) == MEMBER_ACCESS, "the subject is the property");
}

fn void skipped_token_runs_report_unbalanced_brackets()
{
	String[*] sources = { "$assert(a; ", "$echo a); ", "int x @align((1) ; ", "asm(\"nop\" [ ); " };
	foreach (source : sources)
	{
		ParseResult r = parser::parse(mem, string::tformat("fn void f() { %s}", source));
		defer r.free();
		assert(r.has_errors(), "%s: reported", source);
		Report rep = invariants::check(&r);
		assert(rep.shape_ok(), "%s: %s", source, rep.detail);
	}
}

fn void asm_string_takes_attributes()
{
	ParseResult r = parse_tree("fn void f() { asm(\"nop\") @align; asm(\"nop\") @pure @align; asm @pure { nop; } }");
	defer r.free();
	assert(of_kind(&r, ASM_BLOCK).len == 3, "three asm statements");
}

fn void every_ct_for_initializer_may_declare()
{
	ParseResult r = parse_tree("fn void f() { $for var $i = 0, var $j = 9, int $k = 1, $i = 2; $i < 2; $i++: $endfor }");
	defer r.free();
	assert(of_kind(&r, VAR_DECL).len == 3, "three declarations");
}

fn void foreach_variables_take_any_type()
{
	ParseResult r = parse_tree("fn void f() { foreach (t::Foo f : x) {} foreach (a::b::Foo* i, std::List{int} &v : x) {} foreach ($Type e : x) {} foreach ($Typeof(x) e : x) {} foreach (i, v : x) {} }");
	defer r.free();
	NodeId[] loops = of_kind(&r, FOREACH);
	assert(loops.len == 5, "five loops");
	NodeId variable = r.ast.children(loops[0])[2];
	assert(r.ast.kind(r.ast.node(variable).lhs) == TYPE_NAME, "the qualified type belongs to the variable");
}

fn void try_bindings_chain_with_and()
{
	ParseResult r = parse_tree("fn void f() { if (try int b = g() && try int c = g()) {} }");
	defer r.free();
	assert(of_kind(&r, TRY_EXPR).len == 2, "two unwraps");
	NodeId[] chain = of_kind(&r, BINARY);
	assert(chain.len == 1 && text_of(&r, r.ast.node(chain[0]).tok) == "&&", "joined by one &&");
	assert(r.ast.kind(r.ast.node(chain[0]).lhs) == TRY_EXPR && r.ast.kind(r.ast.node(chain[0]).rhs) == TRY_EXPR,
		"which holds both");
	String[*] sources = {
		"if (try b = g() && b > 0 && try c = g(b) && c) {}", "if (try a && try int c = g()) {}",
		"while (try String s = n() && s.len > 0) {}", "if (x, try a = g() && try b = h()) {}",
		"if (try g() && try h()) {}", "if (catch e = g()) {}", "if (try a = g() || b) {}",
	};
	foreach (source : sources)
	{
		ParseResult each = parse_tree(string::tformat("fn void f() { %s }", source));
		each.free();
	}
}

fn void try_binds_a_variable_of_a_compile_time_type()
{
	String[*] types = { "$Type", "$Type*", "$Type[]", "$Type[2]" };
	parser::NodeKind[*] kinds = { TYPE_INFERRED, TYPE_PTR, TYPE_SLICE, TYPE_ARRAY };
	foreach (i, type : types)
	{
		ParseResult r = parse_tree(string::tformat("macro m($Type) { if (try %s x = g()) {} }", type));
		defer r.free();
		NodeId binding = r.ast.node(of_kind(&r, TRY_EXPR)[0]).lhs;
		assert(r.ast.kind(binding) == VAR_DECL, "%s: the unwrap wraps a VAR_DECL", type);
		assert(r.ast.kind(r.ast.node(binding).lhs) == kinds[i], "%s: with that type", type);
	}
	String[*] sources = {
		"if (try $Type a = g() && try $Type b = h()) {}", "while (try $Type x = g()) {}",
		"if (a, try $Type x = g()) {}", "if (catch $Type f = h()) {}", "if (try $Type::size > 0) {}",
	};
	foreach (source : sources)
	{
		ParseResult r = parse_tree(string::tformat("macro m($Type) { %s }", source));
		r.free();
	}
}

fn void an_unfinished_ct_switch_ends_at_the_enclosing_brace()
{
	String[*] switches = { "$switch x: $case 1: a();", "$switch x: $default:", "$switch x: $case 1:", "$switch x:" };
	foreach (unfinished : switches)
	{
		ParseResult r = parser::parse(mem, string::tformat("module t; fn void f() { %s } fn void g() {}", unfinished));
		defer r.free();
		assert(r.errors.len() == 1, "%s: only the missing $endswitch is reported, got %d errors",
			unfinished, r.errors.len());
		assert(r.errors[0].msg == "expected $endswitch", "%s: %s", unfinished, r.errors[0].msg);
		Report rep = invariants::check(&r);
		assert(rep.shape_ok(), "%s: %s", unfinished, rep.detail);
		NodeId[] decls = r.ast.children(r.ast.root);
		assert(decls.len == 3, "%s: module, f and g are top-level, got %d", unfinished, decls.len);
		assert(r.ast.kind(decls[1]) == FN_DECL && r.ast.kind(decls[2]) == FN_DECL, "%s: both functions", unfinished);
		assert(of_kind(&r, ERROR_STMT).len == 0, "%s: the brace is not swallowed as a statement", unfinished);
	}
}

fn void an_asm_block_takes_several_attributes()
{
	ParseResult r = parse_tree("fn void f() { asm @pure @align { nop; } asm @align @pure { nop; } } fn void g() {}");
	defer r.free();
	assert(of_kind(&r, ASM_BLOCK).len == 2, "two asm blocks");
	assert(r.ast.children(r.ast.root).len == 2, "f and g");
}

fn void asm_without_a_brace_leaves_the_enclosing_one()
{
	String[*] broken = { "asm @pure nop;", "asm nop; { x; }", "asm", "asm @pure" };
	foreach (statement : broken)
	{
		ParseResult r = parser::parse(mem, string::tformat("fn void f() { %s } fn void g() {}", statement));
		defer r.free();
		assert(r.has_errors(), "%s: reported", statement);
		Report rep = invariants::check(&r);
		assert(rep.shape_ok(), "%s: %s", statement, rep.detail);
		NodeId[] decls = r.ast.children(r.ast.root);
		assert(decls.len == 2 && r.ast.kind(decls[0]) == FN_DECL && r.ast.kind(decls[1]) == FN_DECL,
			"%s: the function still ends at its own brace, %d declarations", statement, decls.len);
	}
}
