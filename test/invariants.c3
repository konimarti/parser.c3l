<*
 Structural invariants on a parsed tree.

 These catch the parser bugs that corpus conformance misses. Invariant 3
 (content representation) is the one that earns its keep: it makes "we
 silently did not parse $foreach bodies" impossible to ship.

 ## Why invariant 3 is phrased the way it is

 The obvious formulation -- every token is inside exactly one leaf's span --
 is unsatisfiable by ANY parser, not just an incomplete one. Structural
 tokens live on interior nodes: BLOCK's span holds its braces while its
 children are the statements, and no statement covers a brace. Gating on that
 would have had three lanes driving coverage toward a floor they could never
 reach.

 What we actually want to catch is a parser SKIPPING content. So the rule is
 about content tokens only -- identifiers, literals and type keywords, the
 tokens that carry meaning and must each become part of some node:

   every content token is either the principal token (`tok`) of some node,
   or inside the span of a leaf node.

 Punctuation and keywords are exempt: owning those is exactly what interior
 nodes are for. This passes on a correct parser and fails on one that skips
 a function signature -- the discriminating pair is in parse_test.c3.
*>
module c3::parser::invariants;

import c3::parser;
import c3::lexer;
import std::collections::list;
import std::io;

struct Report
{
	bool   spans_nest;
	bool   edges_valid;
	<* Every node of the arena is reached from the root exactly once. *>
	bool   is_tree;
	<* Siblings do not overlap, and are listed in source order. *>
	bool   siblings_ordered;
	<* Every node holds both halves of each bracket pair it touches. Checked on clean parses only. *>
	bool   brackets_balanced;
	bool   content_represented;
	<* First failure found, for the test output. *>
	String detail;
	<* Content tokens that no node represents. *>
	sz     unrepresented;
}

<* The invariants that hold on any input, however broken. *>
fn bool Report.shape_ok(&self) @inline
	=> self.spans_nest && self.edges_valid && self.is_tree && self.siblings_ordered && self.brackets_balanced;

fn bool Report.ok(&self) @inline => self.shape_ok() && self.content_represented;

fn void Report.fail(&self, bool* flag, String why)
{
	*flag = false;
	if (!self.detail.len) self.detail = why;
}

<*
 Kinds whose child list has fixed slots that ast.c3 documents out of source
 order (names after the initialiser, loop variables after the body, ...).
 Their children must still not overlap.
*>
fn bool slots_follow_source(NodeKind k) @local
{
	switch (k)
	{
		case FOREACH: case FOREACH_R: case CT_FOREACH: case GLOBAL_DECL: case PARAM: case CONST_DECL:
		case TYPEDEF_DECL: case ALIAS_DECL: case ENUM_DECL:
			return false;
		default:
			return true;
	}
}

<*
 True for tokens that carry meaning and so must belong to some node.

 Punctuation, operators and control keywords are deliberately absent: those
 are what interior nodes own.
*>
fn bool is_content(TokenType t)
{
	switch (t)
	{
		case IDENT:
		case CONST_IDENT:
		case TYPE_IDENT:
		case AT_IDENT:
		case AT_TYPE_IDENT:
		case AT_CONST_IDENT:
		case HASH_IDENT:
		case CT_IDENT:
		case CT_TYPE_IDENT:
		case CT_CONST_IDENT:
		case INTEGER:
		case REAL:
		case STRING:
		case CHAR_LITERAL:
		case BYTES:
			return true;
		default:
			return parser::is_base_type(t);
	}
}

<*
 Check invariants 1-3, and the tree shape, on a parsed tree.
 @param r : "a result from parser::parse"
*>
fn Report check(ParseResult* r)
{
	Report rep = {
		.spans_nest = true, .edges_valid = true, .content_represented = true,
		.is_tree = true, .siblings_ordered = true, .brackets_balanced = true,
	};
	sz ntok = r.toks.len();

	List{char} seen;
	seen.tinit();
	for (sz i = 0; i < ntok; i++) seen.push(0);

	List{char} visits;
	visits.tinit();
	for (sz i = 0; i < r.ast.len(); i++) visits.push(0);

	check_node(r, r.ast.root, &rep, &seen, &visits, 0);

	for (sz i = 1; i < r.ast.len(); i++)
	{
		if (visits[i]) continue;
		Node* n = r.ast.node((NodeId)i);
		rep.fail(&rep.is_tree, string::tformat("node %d (%s) [%d,%d] is not reachable from the root",
			i, n.kind, n.first_tok, n.last_tok));
		break;
	}

	// Every token is inside the root.
	Node* root = r.ast.node(r.ast.root);
	if (ntok > 0 && (root.first_tok != 0 || (sz)root.last_tok != ntok - 1))
	{
		rep.fail(&rep.spans_nest, string::tformat("the root spans [%d,%d] of %d tokens",
			root.first_tok, root.last_tok, ntok));
	}
	if (!r.has_errors()) check_brackets(r, &rep);

	for (sz i = 0; i < ntok; i++)
	{
		if (seen[i]) continue;
		if (!is_content(r.toks.type_at((uint)i))) continue;
		rep.unrepresented++;
		if (!rep.detail.len)
		{
			rep.detail = string::tformat("token %d '%s' (%s) belongs to no node",
				i, r.toks.text_at((uint)i), r.toks.type_at((uint)i));
		}
	}
	if (rep.unrepresented > 0) rep.content_represented = false;
	return rep;
}

<* How `t` changes the bracket nesting depth. *>
fn int bracket_step(TokenType t) @local
{
	switch (t)
	{
		case LPAREN: case LBRACKET: case LBRACE: case LVEC: return 1;
		case RPAREN: case RBRACKET: case RBRACE: case RVEC: return -1;
		default: return 0;
	}
}

<*
 No node's span may cut through a bracket pair: `(a + 2) * 3` must not give a
 `*` node that starts at `a`. With `depth[i]` the nesting depth before token
 `i`, a span is balanced when the depth ends where it began and never drops
 below that on the way.
*>
fn void check_brackets(ParseResult* r, Report* rep) @local
{
	sz ntok = r.toks.len();
	List{int} depth;
	depth.tinit();
	depth.push(0);
	for (sz i = 0; i < ntok; i++) depth.push(depth[i] + bracket_step(r.toks.type_at((uint)i)));
	for (sz id = 1; id < r.ast.len(); id++)
	{
		Node* n = r.ast.node((NodeId)id);
		if ((sz)n.last_tok >= ntok) continue;
		int base = depth[(sz)n.first_tok];
		bool ok = depth[(sz)n.last_tok + 1] == base;
		for (sz t = (sz)n.first_tok + 1; ok && t <= (sz)n.last_tok; t++) ok = depth[t] >= base;
		if (!ok)
		{
			rep.fail(&rep.brackets_balanced, string::tformat("node %d (%s) [%d,%d] has unbalanced brackets, from '%s'",
				id, n.kind, n.first_tok, n.last_tok, r.toks.text_at(n.first_tok)));
			return;
		}
	}
}

<*
 Recursive half of `check`. Verifies invariants 1 and 2 on this node, then
 recurses; marks cover for leaves only, so overlapping leaf spans are caught.
*>
fn void check_node(ParseResult* r, NodeId id, Report* rep, List{char}* seen, List{char}* visits, uint depth) @local
{
	if (id == parser::NONE) return;
	if (depth > 4096)
	{
		rep.edges_valid = false;
		rep.detail = "tree nests deeper than 4096: probable cycle";
		return;
	}

	// Invariant 2: the id must address a real node.
	if ((sz)id >= r.ast.len())
	{
		rep.edges_valid = false;
		if (!rep.detail.len) rep.detail = string::tformat("node id %d is out of range", id);
		return;
	}

	Node* n = r.ast.node(id);
	sz ntok = r.toks.len();

	if ((*visits)[(sz)id])
	{
		rep.fail(&rep.is_tree, string::tformat("node %d (%s) [%d,%d] has two parents",
			id, n.kind, n.first_tok, n.last_tok));
		return;
	}
	visits.set((sz)id, 1);
	// A node's principal token is represented by that node, whatever its shape.
	if ((sz)n.tok < ntok) seen.set((sz)n.tok, 1);

	// Invariant 1: the span must be ordered and hold the principal token.
	if (n.first_tok > n.last_tok || n.tok < n.first_tok || n.tok > n.last_tok)
	{
		rep.spans_nest = false;
		if (!rep.detail.len)
		{
			rep.detail = string::tformat("node %d (%s) has span [%d,%d] with tok %d",
				id, n.kind, n.first_tok, n.last_tok, n.tok);
		}
	}
	if (ntok > 0 && (sz)n.last_tok >= ntok)
	{
		rep.spans_nest = false;
		if (!rep.detail.len)
		{
			rep.detail = string::tformat("node %d (%s) span ends at %d, past the last token %d",
				id, n.kind, n.last_tok, ntok - 1);
		}
	}

	// A vector type stands for the '@simd' that ends it (see ast.c3).
	if (n.kind == TYPE_VEC && (sz)n.last_tok < ntok && r.toks.text_at(n.last_tok) == "@simd")
	{
		seen.set((sz)n.last_tok, 1);
	}

	NodeId[] kids = parser::child_ids(&r.ast, id);
	if (!kids.len)
	{
		// A leaf represents everything in its span: PATH stands for `a::b`,
		// a literal for its token.
		for (sz t = (sz)n.first_tok; t <= (sz)n.last_tok && t < ntok; t++) seen.set(t, 1);
		return;
	}
	foreach (kid : kids)
	{
		if ((sz)kid >= r.ast.len()) continue;
		Node* c = r.ast.node(kid);
		// Invariant 1: a child's span must sit inside its parent's.
		if (c.first_tok < n.first_tok || c.last_tok > n.last_tok)
		{
			rep.spans_nest = false;
			if (!rep.detail.len)
			{
				rep.detail = string::tformat("child %d (%s) span [%d,%d] escapes parent %d (%s) [%d,%d]",
					kid, c.kind, c.first_tok, c.last_tok, id, n.kind, n.first_tok, n.last_tok);
			}
		}
		check_node(r, kid, rep, seen, visits, depth + 1);
	}
	check_siblings(r, id, kids, rep);
}

fn void check_siblings(ParseResult* r, NodeId parent, NodeId[] kids, Report* rep) @local
{
	List{NodeId} sorted;
	sorted.tinit();
	bool in_order = true;
	foreach (kid : kids)
	{
		if ((sz)kid >= r.ast.len()) return;
		// Insertion sort by start: lists are in order already, save a few.
		sz at = sorted.len();
		while (at > 0 && r.ast.node(sorted[at - 1]).first_tok > r.ast.node(kid).first_tok) at--;
		if (at != sorted.len()) in_order = false;
		sorted.insert_at(at, kid);
	}
	NodeKind kind = r.ast.kind(parent);
	if (!in_order && slots_follow_source(kind))
	{
		rep.fail(&rep.siblings_ordered, string::tformat("the children of node %d (%s) are not in source order",
			parent, kind));
	}
	for (sz i = 1; i < sorted.len(); i++)
	{
		Node* a = r.ast.node(sorted[i - 1]);
		Node* b = r.ast.node(sorted[i]);
		if (b.first_tok > a.last_tok) continue;
		rep.fail(&rep.siblings_ordered, string::tformat("siblings %s [%d,%d] and %s [%d,%d] under %s overlap",
			a.kind, a.first_tok, a.last_tok, b.kind, b.first_tok, b.last_tok, kind));
		return;
	}
}
