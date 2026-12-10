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
