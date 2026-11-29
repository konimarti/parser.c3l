module c3::parser::parse_test @test;

import c3::parser;
import c3::parser::invariants;
import std::io;

const String SRC = `
module demo;
import std::io;

fn void main()
{
	foo;
	{
		bar;
	}
}
`;

fn void parses_without_error()
{
	ParseResult r = parser::parse(mem, SRC);
	defer r.free();
	assert(!r.lex_failed, "clean source lexes");
	assert(r.ast.root != parser::NONE, "a root is produced");
	assert(r.ast.len() > 1, "nodes beyond the sentinel exist");
}

fn void spans_and_edges_hold()
{
	ParseResult r = parser::parse(mem, SRC);
	defer r.free();
	Report rep = invariants::check(&r);
	assert(rep.edges_valid, "invariant 2, edge validity: %s", rep.detail);
	assert(rep.spans_nest, "invariant 1, span nesting: %s", rep.detail);
}

<*
 Invariant 3 must PASS on input the parser handles completely.

 This is half of the discriminating pair. If it ever fails, the invariant has
 been phrased as something no parser can satisfy -- which is exactly what the
 first formulation (every token inside a leaf span) did, because structural
 tokens like braces live on interior nodes by design.
*>
fn void content_invariant_passes_on_fully_parsed_input()
{
	ParseResult r = parser::parse(mem, "module demo;");
	defer r.free();
	Report rep = invariants::check(&r);
	assert(rep.content_represented,
		"a fully parsed file must satisfy invariant 3: %s", rep.detail);
}

fn void malformed_input_still_returns_a_tree()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { @@@ ; }");
	defer r.free();
	assert(r.has_errors(), "garbage is reported");
	assert(r.ast.root != parser::NONE, "but a tree is still returned");
	Report rep = invariants::check(&r);
	assert(rep.edges_valid, "edges stay valid on malformed input: %s", rep.detail);
	assert(rep.spans_nest, "spans stay valid on malformed input: %s", rep.detail);
}

fn void unterminated_input_does_not_hang()
{
	ParseResult r = parser::parse(mem, "module demo; fn void f() { ");
	defer r.free();
	assert(r.ast.root != parser::NONE, "truncated input still yields a tree");
}

<* Parse `src` and require that it returns, with errors, a root and valid edges and spans. *>
macro void assert_recovers(String src) @local
{
	ParseResult r = parser::parse(mem, src);
	defer r.free();
	assert(r.has_errors(), "broken input is reported: %s", src);
	assert(r.ast.root != parser::NONE, "a tree is returned: %s", src);
	Report rep = invariants::check(&r);
	assert(rep.edges_valid && rep.spans_nest, "%s: %s", src, rep.detail);
}

fn void ct_switch_recovery_stops_at_a_closing_brace()
{
	assert_recovers("fn void f() { $switch x: y } }");
	assert_recovers("fn void f() { $switch x: } }");
	assert_recovers("fn void f() { $switch x: y }");
	// Used to hang although c3c accepts it.
	ParseResult r = parser::parse(mem, "module t; fn void main() { $switch int[]::size: $default: $endswitch }");
	defer r.free();
	assert(r.ast.root != parser::NONE, "a tree is returned");
}

fn void nothing_at_the_end_of_the_file_claims_the_last_token()
{
	ParseResult r = parser::parse(mem, "alias Aa = attrdef @x");
	defer r.free();
	ParseResult s = parser::parse(mem, "attrdef @Foo @x");
	defer s.free();
	Report rep = invariants::check(&r);
	assert(rep.shape_ok(), "%s", rep.detail);
	rep = invariants::check(&s);
	assert(rep.shape_ok(), "%s", rep.detail);
}

fn void unclosed_typeof_parenthesis_ends()
{
	assert_recovers("fn void f() { $Typeof(");
	assert_recovers("fn void f() { $typefrom(");
	assert_recovers("fn void f() { $Typeof(a(b)");
	assert_recovers("fn void f() { $typefrom((x");
}
