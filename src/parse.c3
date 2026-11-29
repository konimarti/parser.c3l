<*
 Parser state, token helpers and recovery.

 FROZEN INTERFACE.

 The grammar is split across four entry points, each in its own file, and
 each reaches the token stream only through the helpers here:

   parse_expr(Parser*, Prec)   parse_expr.c3
   parse_stmt(Parser*)         parse_stmt.c3
   parse_block(Parser*)        parse_stmt.c3
   parse_decl(Parser*)         parse_decl.c3
   parse_type(Parser*)         parse_type.c3

 They call each other only through those entry points, never by reaching
 into one another's internals.
*>
module c3::parser;

import c3::lexer;
import std::collections::list;

<*
 Expression precedence, loosest to tightest, as in c3c's
 resources/grammar/grammar.y. Used by `parse_expr` for precedence climbing.
*>
enum Prec : char
{
	LOWEST,
	ASSIGNMENT,
	TERNARY,
	OR,
	AND,
	RELATIONAL,
	ADDITIVE,
	BIT,
	SHIFT,
	MULT,
	UNARY,
	POSTFIX,
}

<* Deeply nested input is a recovery event, not a stack overflow. *>
const uint MAX_DEPTH = 256;

<* The one error that reports an exhausted step budget: always a parser bug. *>
const String GAVE_UP = "parser stopped: no progress within its step budget";

<* Steps (productions entered and errors recorded) allowed per token, on top of a fixed floor. *>
const sz STEPS_PER_TOKEN = 16;
const sz STEPS_FLOOR = 1024;

struct Parser
{
	TokenList*      toks;
	Ast*            ast;
	<* Cursor into `toks.code`. *>
	uint            pos;
	ParseErrorList* errors;
	<*
	 Set while parsing an expression in statement position, where a `{` opens
	 a block rather than an initializer list. This is what c3c's grammar
	 expresses by duplicating the whole precedence chain as `*_stmt_expr`;
	 we thread one flag instead.
	*>
	bool            no_init_list;
	uint            depth;
	<* Steps taken and allowed, see `Parser.step`. The budget is 0 until the first one. *>
	sz              steps;
	sz              budget;
}

// --- Token access -----------------------------------------------------------

<* The token `ahead` positions from the cursor. Reads past the end are EOF. *>
fn Token Parser.peek(&self, uint ahead = 0) @inline => self.toks.tok(self.pos + ahead);

fn TokenType Parser.peek_type(&self, uint ahead = 0) @inline
	=> self.toks.type_at(self.pos + ahead);

fn bool Parser.at(&self, TokenType t) @inline => self.peek_type() == t;

fn bool Parser.at_end(&self) @inline => (sz)self.pos >= self.toks.len();

<* Consume the current token and return its index. *>
fn uint Parser.advance(&self)
{
	uint at = self.pos;
	if (!self.at_end()) self.pos++;
	return at;
}

<* Consume the current token if it is `t`. *>
fn bool Parser.match(&self, TokenType t)
{
	if (!self.at(t)) return false;
	self.pos++;
	return true;
}

<*
 Consume `t`, or record one error and leave the cursor where it is.
 @return "true when the token was there"
*>
fn bool Parser.expect(&self, TokenType t, String what)
{
	if (self.match(t)) return true;
	self.error(what);
	return false;
}

// --- Errors and recovery ----------------------------------------------------

<*
 Record one problem at the cursor.

 One diagnostic per recovery event: cascades are worse than silence, so
 callers report once and then sync.
*>
fn void Parser.error(&self, String msg)
{
	self.errors.push({ .tok = self.pos, .msg = msg });
	self.step();
}

<*
 The last line of defence for "parsing always returns". Every loop here stops
 when it does not advance; should one ever miss that, or a production re-parse
 without bound, the step count passes a limit linear in the token count and
 the cursor jumps to the end, which ends every loop.
*>
fn void Parser.step(&self) @inline
{
	if (++self.steps > self.budget) self.over_budget();
}

fn void Parser.over_budget(&self) @noinline
{
	if (!self.budget)
	{
		self.budget = STEPS_FLOOR + STEPS_PER_TOKEN * self.toks.len();
		return;
	}
	if (self.steps == self.budget + 1) self.errors.push({ .tok = self.pos, .msg = GAVE_UP });
	self.pos = (uint)self.toks.len();
}

<*
 How many levels below `MAX_DEPTH` recovery stops parsing the blocks it
 skips over and only counts their braces.
*>
const uint RECOVERY_HEADROOM = 8;

<*
 Recovery has reached a `{`: parse the block it opens into `found`, so that
 its statements stay in the tree. One diagnostic per recovery event, so what
 goes wrong inside the block is not reported.

 @return "false when nested too deeply to parse it; the cursor has not moved"
*>
fn bool Parser.recover_block(&self, List{NodeId}* found)
{
	if (self.depth + RECOVERY_HEADROOM >= MAX_DEPTH) return false;
	sz errors = self.errors.len();
	bool saved = self.no_init_list;
	self.no_init_list = false;
	found.push(parse_block(self));
	self.no_init_list = saved;
	while (self.errors.len() > errors && (*self.errors)[self.errors.len() - 1].msg != GAVE_UP)
	{
		self.errors.remove_last();
	}
	return true;
}

<*
 Advance past the next `;` or braced block, or stop (without consuming) at a
 `}` at or below the current brace depth. Blocks passed on the way are parsed
 into `found`. Shared scan behind `sync_stmt` below (ERROR_STMT) and
 `parse_decl.c3`'s `sync_member` (ERROR_DECL) -- same recovery, different
 error node kind.
*>
fn void Parser.sync_to_own_level(&self, List{NodeId}* found)
{
	int depth = 0;
	while (!self.at_end())
	{
		switch (self.peek_type())
		{
			case LBRACE:
				if (!depth && self.recover_block(found))
				{
					// A block ends a statement, with or without a ';'.
					self.match(EOS);
					return;
				}
				depth++;
			case RBRACE:
				// A closing brace at our own level ends the statement; leave
				// it for the enclosing block to consume.
				if (depth == 0) return;
				depth--;
			case EOS:
				if (depth == 0)
				{
					self.advance();
					return;
				}
			default:
				break;
		}
		self.advance();
	}
}

<*
 Skip to just past the next `;` or block, or to a `}` at or below the current
 brace depth, and return an ERROR_STMT node spanning everything skipped.
*>
fn NodeId Parser.sync_stmt(&self)
{
	uint first = self.pos;
	List{NodeId} found;
	found.tinit();
	self.sync_to_own_level(&found);
	return self.recovery_node(ERROR_STMT, first, &found);
}

<* An ERROR_DECL / ERROR_STMT from `first` to the cursor, holding `found`. *>
fn NodeId Parser.recovery_node(&self, NodeKind kind, uint first, List{NodeId}* found)
{
	NodeId id = self.error_node(kind, first);
	// A found block was consumed, so there is a node to hold it.
	if (found.len()) self.set_children(id, found.to_tarray());
	return id;
}

<* Give the error node `id` the child list `kids` and widen its span over them. *>
fn void Parser.set_children(&self, NodeId id, NodeId[] kids)
{
	NodeId[<2>] range = self.ast.add_children(kids);
	Node* n = self.ast.node(id);
	n.lhs = range[0];
	n.rhs = range[1];
	uint[<2>] span = self.widen_to_children(n.first_tok, n.last_tok, n.kind, n.lhs, n.rhs);
	n.first_tok = span[0];
	n.last_tok = span[1];
	n.tok = span[0];
}

<*
 Called where a production that began at token `first`, when the arena held
 `mark` nodes, has returned `id`. If it failed, whatever it had finished
 before the error has no parent: that becomes a child of its error node,
 which then spans the whole broken construct.

 @return "`id`, or the error node made for a failure that consumed nothing past its last finished part"
*>
fn NodeId Parser.adopt(&self, NodeId id, NodeKind kind, NodeId mark, uint first) @inline
{
	if (id != NONE && !self.ast.kind(id).is_error()) return id;
	return self.adopt_into_error(id, kind, mark, first);
}

fn NodeId Parser.adopt_into_error(&self, NodeId id, NodeKind kind, NodeId mark, uint first)
{
	if (id == NONE) id = self.error_node(kind, first);
	if (id == NONE) return NONE;
	if (first < self.ast.node(id).first_tok)
	{
		Node* n = self.ast.node(id);
		n.first_tok = n.tok = first;
	}
	if (self.ast.len() == mark) return id;
	bool[] owned = mem::temp_array(bool, self.ast.len() - mark);
	for (NodeId i = mark; i < self.ast.len(); i++)
	{
		foreach (kid : child_ids(self.ast, i)) if (kid >= mark) owned[kid - mark] = true;
	}
	List{NodeId} kids;
	kids.tinit();
	foreach (kid : self.ast.children(id)) kids.push(kid);
	sz had = kids.len();
	for (NodeId i = mark; i < self.ast.len(); i++)
	{
		if (i == id || owned[i - mark]) continue;
		// In source order, so that the list is a valid one.
		sz at = kids.len();
		while (at > 0 && self.ast.node(kids[at - 1]).first_tok > self.ast.node(i).first_tok) at--;
		kids.insert_at(at, i);
	}
	if (kids.len() > had) self.set_children(id, kids.to_tarray());
	return id;
}

<* True for tokens that can begin a top-level declaration. *>
fn bool starts_decl(TokenType t)
{
	switch (t)
	{
		case MODULE:
		case IMPORT:
		case FUNC:
		case MACRO:
		case ATTRMACRO:
		case STRUCT:
		case UNION:
		case ENUM:
		case BITSTRUCT:
		case INTERFACE:
		case TYPEDEF:
		case ALIAS:
		case CONST:
		case ATTRDEF:
		case FAULTDEF:
		case CONSTDEF:
		case CONSTSET:
		case STATIC:
		case EXTERN:
		case TLOCAL:
			return true;
		default:
			return false;
	}
}

<*
 Skip to the next declaration start at brace depth zero and return an
 ERROR_DECL node spanning what was skipped.
*>
fn NodeId Parser.sync_decl(&self)
{
	uint first = self.pos;
	List{NodeId} found;
	found.tinit();
	int depth = 0;
	// Always consume at least one token, or a non-decl token at depth 0 loops.
	if (!self.at(LBRACE)) self.advance();
	while (!self.at_end())
	{
		switch (self.peek_type())
		{
			case LBRACE:
				if (!depth && self.recover_block(&found)) continue;
				depth++;
			case RBRACE:
				if (depth > 0) depth--;
			default:
				if (depth == 0 && self.pos > first && starts_decl(self.peek_type()))
				{
					return self.recovery_node(ERROR_DECL, first, &found);
				}
		}
		self.advance();
	}
	return self.recovery_node(ERROR_DECL, first, &found);
}

<*
 An error node spanning `first` through the token before the cursor, or NONE
 when nothing from `first` on has been consumed. A node must cover tokens of
 its own: one that claimed the unconsumed token would overlap whichever
 sibling consumes it. The recorded ParseError still marks the place.
*>
fn NodeId Parser.error_node(&self, NodeKind kind, uint first)
{
	if (self.pos <= first) return NONE;
	return self.ast.add(kind, first, first, self.pos - 1);
}

<* `tok`, or the last token when `tok` lies past the end of the file. *>
fn uint Parser.clamp(&self, uint tok) @inline
{
	sz len = self.toks.len();
	if ((sz)tok < len) return tok;
	return len > 0 ? (uint)len - 1 : 0;
}

<*
 For constructs that are skipped token by token (the body of `asm`, say):
 report it when the tokens from `first` to the cursor do not pair up their
 brackets, so that skipping never accepts broken input silently.
*>
fn void Parser.require_balanced(&self, uint first)
{
	int depth = 0;
	for (uint i = first; i < self.pos && depth >= 0; i++)
	{
		switch (self.toks.type_at(i))
		{
			case LPAREN: case LBRACKET: case LBRACE: case LVEC: depth++;
			case RPAREN: case RBRACKET: case RBRACE: case RVEC: depth--;
			default: break;
		}
	}
	if (depth != 0) self.error("unbalanced brackets");
}

<* Guard deep nesting. Callers that get false must recover, not recurse. *>
fn bool Parser.enter(&self)
{
	self.step();
	if (self.depth >= MAX_DEPTH)
	{
		self.error("expression or statement nests too deeply");
		return false;
	}
	self.depth++;
	return true;
}

fn void Parser.leave(&self) @inline => self.depth--;

<*
 Close a node that began at `first`: its span runs from `first` to the
 last consumed token, widened on BOTH ends if needed to cover every
 child's span. NONE when that covers no consumed token at all.

 The widening matters on a path that records an error without consuming a
 token: `self.pos` has not moved past the token a child's span already
 reaches, so the naive `self.pos - 1` would make the parent's span narrower
 than its own child's on the high end -- and a child built from a type or
 sub-expression parsed before `first` was captured can reach earlier than
 `first` on the low end, which would break span nesting (child span ⊆
 parent span). Fixed once here rather than requiring every call site that
 builds a node to get the bookkeeping right.
*>
fn NodeId Parser.finish(&self, NodeKind kind, uint tok, uint first,
                        NodeId lhs = NONE, NodeId rhs = NONE)
{
	uint start = self.clamp(first);
	uint last = self.pos > start ? self.pos - 1 : start;
	uint[<2>] span = self.widen_to_children(start, last, kind, lhs, rhs);
	// Nothing consumed and no child with tokens: there is nothing here, for
	// the reason given at `error_node`.
	if (self.pos <= first && span[0] == start && span[1] == start) return NONE;
	// `tok` must lie in the span even where a caller passes a token that is
	// missing from the input.
	uint at = tok < span[0] ? span[0] : tok > span[1] ? span[1] : tok;
	return self.ast.add(kind, at, span[0], span[1], lhs, rhs);
}

<*
 See `Parser.finish`. Interprets lhs/rhs per the node's actual shape and
 returns [widened_first, widened_last].
*>
fn uint[<2>] Parser.widen_to_children(&self, uint first, uint last, NodeKind kind, NodeId lhs, NodeId rhs)
{
	if (kind.is_list_bearing())
	{
		if (!rhs) return { first, last };
		for (sz i = (sz)lhs; i < (sz)lhs + (sz)rhs; i++)
		{
			NodeId child = self.ast.extra[i];
			if (child == NONE) continue;
			Node* n = self.ast.node(child);
			if (n.first_tok < first) first = n.first_tok;
			if (n.last_tok > last) last = n.last_tok;
		}
		return { first, last };
	}
	if (lhs != NONE)
	{
		Node* n = self.ast.node(lhs);
		if (n.first_tok < first) first = n.first_tok;
		if (n.last_tok > last) last = n.last_tok;
	}
	if (rhs != NONE)
	{
		Node* n = self.ast.node(rhs);
		if (n.first_tok < first) first = n.first_tok;
		if (n.last_tok > last) last = n.last_tok;
	}
	return { first, last };
}

// --- Translation unit -------------------------------------------------------

<*
 Parse a whole file: declarations until the stream runs out.

 Recovery policy lives here rather than in a lane, so that one malformed
 declaration can never consume the rest of the file.
*>
fn NodeId Parser.parse_unit(&self)
{
	NodeId[] decls = self.collect_decls();
	NodeId[<2>] range = self.ast.add_children(decls);
	uint last = self.toks.len() > 0 ? (uint)self.toks.len() - 1 : 0;
	return self.ast.add(BLOCK, 0, 0, last, range[0], range[1]);
}

fn NodeId[] Parser.collect_decls(&self)
{
	List{NodeId} out;
	out.tinit();
	while (!self.at_end())
	{
		uint before = self.pos;
		NodeId mark = (NodeId)self.ast.len();
		NodeId d = parse_decl(self);
		d = self.adopt(d, ERROR_DECL, mark, before);
		// A lane that returns without consuming would spin forever; the
		// parser must always make progress.
		if (self.pos == before)
		{
			self.advance();
			if (d == NONE) d = self.error_node(ERROR_DECL, before);
		}
		if (d != NONE) out.push(d);
	}
	return out.to_tarray();
}
