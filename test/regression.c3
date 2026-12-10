<* Behaviour that once broke. Every parse here is also checked for leaks. *>
module c3::parser::regression;

import c3::parser;
import std::collections::list;
import std::core::dstring;
import std::core::mem::allocators;

<*
 Fail unless freeing `r` releases everything `t` handed out for it. The second
 `free` must be harmless.
*>
fn void release(ParseResult* r, TrackingAllocator* t) @local
{
	r.free();
	r.free();
	assert(t.allocation_count() == 0, "%d allocations left after free()", t.allocation_count());
}

fn bool count_node(Ast* ast, NodeId id, any ctx) @local
{
	sz* count = anycast(ctx, sz)!!;
	(*count)++;
	return true;
}

fn void walk_survives_a_very_long_operator_chain() @test
{
	const OPERANDS = 100_000;
	DString src;
	src.init(mem);
	defer src.free();
	src.append("module a; fn int f(int a) { return a");
	for (int i = 1; i < OPERANDS; i++) src.append(" + a");
	src.append("; }");

	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, src.str_view());
	assert(!r.has_errors(), "the chain parses cleanly");
	assert(r.ast.len() > 2 * OPERANDS - 1, "one node per operand and operator");

	sz visited = 0;
	parser::walk(&r.ast, r.ast.root, &count_node, &visited);
	// Every node but the NONE sentinel, each exactly once.
	assert(visited == r.ast.len() - 1, "visited %d of %d nodes", visited, r.ast.len() - 1);
	release(&r, &t);
}

struct Trace @local
{
	List{NodeId} seen;
	<* Do not descend into nodes of this kind. *>
	NodeKind     skip;
}

fn bool record_node(Ast* ast, NodeId id, any ctx) @local
{
	Trace* trace = anycast(ctx, Trace)!!;
	trace.seen.push(id);
	return ast.kind(id) != trace.skip;
}

<* The documented order, spelled with recursion over `child_ids`. *>
fn void expected_order(Ast* ast, NodeId id, NodeKind skip, List{NodeId}* out) @local
{
	out.push(id);
	if (ast.kind(id) == skip) return;
	foreach (kid : parser::child_ids(ast, id)) expected_order(ast, kid, skip, out);
}

fn void walk_visits_parents_first_left_to_right_and_skips_on_false() @test
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	// `return;` and the `if` without `else` leave NONE edges.
	ParseResult r = parser::parse(&t, "module a; fn void f() { if (a + b) g(c, d * e); h = i; return; }");
	assert(!r.has_errors(), "the input parses cleanly");

	foreach (skip : (NodeKind[]){ NONE_NODE, CALL, BINARY, BLOCK })
	{
		Trace trace = { .skip = skip };
		trace.seen.tinit();
		parser::walk(&r.ast, r.ast.root, &record_node, &trace);
		List{NodeId} expected;
		expected.tinit();
		expected_order(&r.ast, r.ast.root, skip, &expected);
		assert(trace.seen.array_view() == expected.array_view(), "visit order differs when skipping %s", skip);
	}

	// Skipping the call leaves out its children, not what follows it.
	Trace trace = { .skip = CALL };
	trace.seen.tinit();
	parser::walk(&r.ast, r.ast.root, &record_node, &trace);
	List{char} names;
	names.tinit();
	foreach (id : trace.seen)
	{
		if (r.ast.kind(id) == IDENT) names.push(r.toks.text_at(r.ast.node(id).tok)[0]);
	}
	assert((String)names.array_view() == "abhi", "visited %s", (String)names.array_view());

	sz visited = 0;
	parser::walk(&r.ast, parser::NONE, &count_node, &visited);
	assert(visited == 0, "NONE is never visited");
	release(&r, &t);
}

<* The tree under `id` as `KIND:token(child child)`, so that two trees compare as strings. *>
fn void render(ParseResult* r, NodeId id, DString* out) @local
{
	out.appendf("%s:%s(", r.ast.kind(id), r.toks.text_at(r.ast.node(id).tok));
	foreach (kid : parser::child_ids(&r.ast, id)) render(r, kid, out);
	out.append(")");
}

<* The tree of `expr` as the value of `x = expr;`. *>
fn String tree_of(String expr) @local
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, string::tformat("module a; fn void f() { x = %s; }", expr));
	assert(!r.has_errors(), "%s: %s", expr, r.errors.len() ? r.errors[0].msg : "lex error");
	DString out;
	out.init(tmem);
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) == ASSIGN) render(&r, r.ast.node(i).rhs, &out);
	}
	release(&r, &t);
	return out.str_view();
}

fn void assert_same_tree(String expr, String plain) @local
{
	String got = tree_of(expr);
	String want = tree_of(plain);
	assert(got == want, "%s gives %s, but %s gives %s", expr, got, plain, want);
}

fn void a_cast_type_may_have_extra_parentheses() @test
{
	assert_same_tree("((int))p[0]", "(int)p[0]");
	assert_same_tree("(((int)))p[0]", "(int)p[0]");
	assert_same_tree("((int*))p", "(int*)p");
	assert_same_tree("((int[4]))p", "(int[4])p");
	assert_same_tree("((a::Foo))p", "(a::Foo)p");
	assert_same_tree("((Foo))p", "(Foo)p");
	assert_same_tree("((int)) - b", "(int) - b");
	assert_same_tree("((int))(b)", "(int)(b)");
	assert_same_tree("(((int))p[0])", "(int)p[0]");
	// A parenthesised type before braces casts the initializer list.
	assert_same_tree("((Foo)){ 1 }", "(Foo){ 1 }");
	assert(tree_of("((int))p[0]") == "CAST:((TYPE_BASE:int()SUBSCRIPT:[(IDENT:p()INT_LIT:0()))",
		"got %s", tree_of("((int))p[0]"));
}

fn void parentheses_around_a_value_are_not_a_cast() @test
{
	assert_same_tree("((a))", "a");
	assert_same_tree("((a))(b)", "a(b)");
	assert_same_tree("((a)) - b", "a - b");
	assert_same_tree("((a))[0]", "a[0]");
	assert_same_tree("((A_CONST)) - b", "A_CONST - b");
	assert_same_tree("((int)x)", "(int)x");
	assert_same_tree("((Foo)(x))", "(Foo)x");
	assert_same_tree("((int::max)) - b", "int::max - b");
}

<* The tree under the first node of `kind` in `src`, which must parse cleanly. *>
fn String first_tree(String src, NodeKind kind) @local
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, src);
	assert(!r.has_errors(), "%s: %s", src, r.errors.len() ? r.errors[0].msg : "lex error");
	DString out;
	out.init(tmem);
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) != kind) continue;
		render(&r, i, &out);
		break;
	}
	release(&r, &t);
	return out.str_view();
}

fn void compile_time_statements_keep_their_expressions() @test
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, `module a;
fn void f()
{
	g(x, $s[^1] == '+' ? $s : $l, 1);
	$error "o" +++ ($r.len > 0 ??? $r : $s) +++ "x";
	$error "o", $s[^1] == '+' ? $s : $l, 1;
}
macro @m($s)
{
	$assert true : "a", $s[^1] == '+' ? $s : $l;
}
`);
	assert(!r.has_errors(), "the input parses cleanly");
	// `a ??? b : c` is the compile-time ternary: a TERNARY with its own token.
	int ternaries = 0;
	int compile_time = 0;
	for (NodeId i = 1; i < r.ast.len(); i++)
	{
		if (r.ast.kind(i) != TERNARY) continue;
		ternaries++;
		if (r.toks.text_at(r.ast.node(i).tok) == "???") compile_time++;
	}
	assert(ternaries == 4, "expected 4 TERNARY nodes, got %d", ternaries);
	assert(compile_time == 1, "expected one '???', got %d", compile_time);
	release(&r, &t);
}

fn void compile_time_statements_have_the_top_level_shape() @test
{
	String[2][*] cases = {
		{ "$echo a + b;", "CT_ECHO_DECL:$echo(BINARY:+(IDENT:a()IDENT:b()))" },
		{ "$assert a;", "CT_ASSERT_DECL:$assert(IDENT:a())" },
		{ `$assert a : "m", b, c;`, `CT_ASSERT_DECL:$assert(IDENT:a()STRING_LIT:"m"()IDENT:b()IDENT:c())` },
		{ `$error "m";`, `CT_ERROR_DECL:$error(STRING_LIT:"m"())` },
		{ `$error "m", b;`, `CT_ERROR_DECL:$error(STRING_LIT:"m"()IDENT:b())` },
		{ `$expand("x");`, `CT_EXPAND:$expand(STRING_LIT:"x"())` },
	};
	foreach (c : cases)
	{
		NodeKind kind = c[1].starts_with("CT_ECHO") ? NodeKind.CT_ECHO_DECL
			: c[1].starts_with("CT_ASSERT") ? NodeKind.CT_ASSERT_DECL
			: c[1].starts_with("CT_ERROR") ? NodeKind.CT_ERROR_DECL : NodeKind.CT_EXPAND;
		String top = first_tree(string::tformat("module a; %s", c[0]), kind);
		String body = first_tree(string::tformat("module a; fn void f() { %s }", c[0]), kind);
		assert(top == c[1], "top level %s gives %s", c[0], top);
		assert(body == c[1], "statement %s gives %s", c[0], body);
	}
}

fn void malformed_compile_time_statements_are_reported() @test
{
	String[*] broken = {
		"$echo;", "$echo a b;", "$assert;", "$assert a : ;", "$assert a, b;", "$assert a : b, ;",
		"$error;", `$error "m", ;`, "$error a b;", "$expand;", "$expand x;", "$expand();", "$expand(x;",
		"$echo (a;", "$echo a", "$assert", "$error", "$expand(",
	};
	foreach (stmt : broken)
	{
		foreach (format : (String[]){ "module a; fn void f() { %s }", "module a; fn void f() { %s", "module a; %s" })
		{
			TrackingAllocator t;
			t.init(mem);
			defer t.free();
			String src = string::tformat(format, stmt);
			ParseResult r = parser::parse(&t, src);
			assert(r.has_errors(), "no error for: %s", src);
			release(&r, &t);
		}
	}
}

fn void a_top_level_exec_is_a_declaration_holding_its_arguments() @test
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, `module a;
$exec("echo", { "const int X = 1;" });
fn void f() {}
`);
	assert(!r.has_errors(), "%s", r.errors.len() ? r.errors[0].msg : "lex error");
	NodeId[] decls = r.ast.children(r.ast.root);
	assert(decls.len == 3, "module, $exec and fn, got %d declarations", decls.len);
	DString out;
	out.init(tmem);
	render(&r, decls[1], &out);
	assert(out.str_view() == `CT_EXEC:$exec(STRING_LIT:"echo"()INIT_LIST:{(STRING_LIT:"const int X = 1;"()))`,
		"got %s", out.str_view());
	assert(r.ast.kind(decls[1]).is_decl(), "$exec is a declaration");
	release(&r, &t);
}

fn void exec_takes_stdin_and_attributes() @test
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, `module a; $exec("a"); $exec("b", {}, "in") @if(X); fn void f() {}`);
	assert(!r.has_errors(), "%s", r.errors.len() ? r.errors[0].msg : "lex error");
	NodeId[] decls = r.ast.children(r.ast.root);
	assert(decls.len == 4, "got %d declarations", decls.len);
	assert(r.ast.children(decls[1]).len == 1, "command only");
	NodeId[] full = r.ast.children(decls[2]);
	assert(full.len == 4 && r.ast.kind(full[3]) == ATTR, "command, arguments, stdin, attribute");
	release(&r, &t);
}

fn void a_malformed_exec_is_reported() @test
{
	String[*] broken = {
		"$exec;", "$exec();", `$exec("a";`, `$exec("a",);`, `$exec("a")`, "$exec(", "$exec",
	};
	foreach (decl : broken)
	{
		TrackingAllocator t;
		t.init(mem);
		defer t.free();
		ParseResult r = parser::parse(&t, string::tformat("module a; %s", decl));
		assert(r.has_errors(), "no error for: %s", decl);
		release(&r, &t);
	}
}

fn bool record_type_kinds(Ast* ast, NodeId id, any ctx) @local
{
	List{NodeKind}* kinds = anycast(ctx, List{NodeKind})!!;
	if (ast.kind(id).is_type()) kinds.push(ast.kind(id));
	return true;
}

fn void foreach_variables_carry_their_types() @test
{
	TrackingAllocator t;
	t.init(mem);
	defer t.free();
	ParseResult r = parser::parse(&t, "module a; fn void f() { foreach (int i, Foo* x : list) {} foreach (y : list) {} }");
	assert(!r.has_errors(), "the input parses cleanly");

	List{NodeKind} kinds;
	kinds.tinit();
	parser::walk(&r.ast, r.ast.root, &record_type_kinds, &kinds);
	// The return type of `f`, then `int`, then `Foo*` and the `Foo` inside it.
	assert(kinds.array_view() == (NodeKind[]){ TYPE_BASE, TYPE_BASE, TYPE_PTR, TYPE_NAME },
		"walk saw %s", kinds.array_view());

	DString out;
	out.init(tmem);
	for (NodeId id = 1; id < r.ast.len(); id++)
	{
		if (r.ast.kind(id) != FOREACH) continue;
		// collection, body, variable...
		foreach (variable : r.ast.children(id)[2..])
		{
			assert(r.ast.kind(variable) == IDENT, "a loop variable is an IDENT");
			render(&r, variable, &out);
		}
	}
	assert(out.str_view() == "IDENT:i(TYPE_BASE:int())IDENT:x(TYPE_PTR:*(TYPE_NAME:Foo()))IDENT:y()",
		"got %s", out.str_view());
	release(&r, &t);
}
