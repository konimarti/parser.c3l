<*
 Expression grammar.

 Precedence climbing, postfix/call/member/subscript/slice, initializer
 lists, lambdas, try/catch operand grammar and $-expressions.
*>
module c3::parser;

import c3::lexer;
import std::collections::list;

<* Return the binary precedence of `t`, or 0 if `t` is not a binary operator. *>
fn Prec get_binary_prec(TokenType t)
{
	switch (t)
	{
		case EQ:
		case PLUS_ASSIGN:
		case MINUS_ASSIGN:
		case MULT_ASSIGN:
		case DIV_ASSIGN:
		case MOD_ASSIGN:
		case SHL_ASSIGN:
		case SHR_ASSIGN:
		case BIT_AND_ASSIGN:
		case BIT_XOR_ASSIGN:
		case BIT_OR_ASSIGN:
		case CT_CONCAT_ASSIGN:
			return Prec.ASSIGNMENT;

		case QUESTION:
		case ELVIS:
		case QUESTQUEST:
		case CT_TERNARY:
			return Prec.TERNARY;

		case OR:
		case CT_OR_OP:
			return Prec.OR;

		case AND:
		case CT_AND_OP:
			return Prec.AND;

		case LESS:
		case GREATER:
		case LESS_EQ:
		case GREATER_EQ:
		case EQEQ:
		case NOT_EQUAL:
			return Prec.RELATIONAL;

		case PLUS:
		case MINUS:
		case CT_CONCAT_OP:
			return Prec.ADDITIVE;

		case AMP:
		case BIT_OR:
		case BIT_XOR:
			return Prec.BIT;

		case SHL_OP:
		case SHR_OP:
			return Prec.SHIFT;

		case STAR:
		case DIV:
		case MOD:
			return Prec.MULT;

		default:
			return Prec.LOWEST;
	}
}

<* True if the binary operator is right-associative. *>
fn bool is_right_assoc(Prec prec) @inline
{
	return prec == Prec.ASSIGNMENT || prec == Prec.TERNARY;
}

<* True for tokens that can start a unary / prefix expression. *>
fn bool can_start_unary_expr(TokenType t)
{
	switch (t)
	{
		case INTEGER:
		case REAL:
		case STRING:
		case CHAR_LITERAL:
		case BYTES:
		case TRUE:
		case FALSE:
		case NULL:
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
		case AMP:
		case AND:
		case STAR:
		case PLUS:
		case MINUS:
		case BIT_NOT:
		case BIT_XOR:
		case BANG:
		case BANGBANG:
		case PLUSPLUS:
		case MINUSMINUS:
		case ELLIPSIS:
		case LPAREN:
		case LBRACE:
		case BUILTIN:
		case TRY:
		case CATCH:
		case FUNC:
		case CT_VAARG:
		case CT_DEFINED:
		case CT_EMBED:
		case CT_FEATURE:
		case CT_FEAT:
		case CT_EVAL:
		case CT_STRINGIFY:
		case CT_REFLECT:
		case CT_TYPEOF:
		case CT_TYPEFROM:
		case LENGTHOF:
			return true;
		default:
			return is_base_type(t);
	}
}

<* True for identifier tokens allowed after '.' in member access. *>
fn bool is_access_ident(TokenType t)
{
	switch (t)
	{
		case IDENT:
		case CONST_IDENT:
		case TYPE_IDENT:
		case AT_IDENT:
		case HASH_IDENT:
		case TYPEID:
		case CT_IDENT:
			return true;
		default:
			return false;
	}
}

<*
 True when the '(' at the cursor begins a type cast `(type)expr`: the parens
 hold exactly one type, and what follows them can start an operand.

 Pure lookahead on purpose. Trying `parse_type` and rewinding on failure
 parses everything inside the brackets twice, once per nesting level, which
 is exponential for `(int[(int[(int[...`. It must tell a cast `(void*)ptr`
 from a parenthesised type-property expression `(void*::alignment) * 2`.
*>
fn bool is_cast(Parser* p)
{
	if (!p.at(LPAREN)) return false;
	uint at = 1;
	TokenType t = p.peek_type(at);
	if (is_base_type(t) || t == TYPE_IDENT || t == CT_TYPE_IDENT)
	{
		at++;
	}
	else if (t == CT_TYPEOF || t == CT_TYPEFROM)
	{
		if (p.peek_type(at + 1) != LPAREN) return false;
		at = skip_brackets(p, at + 1);
	}
	else
	{
		// A module-path qualifier (`ns::Type`) also starts a type.
		at = qualified_path_end(p, at);
		if (at == 1) return false;
	}
	while (true)
	{
		t = p.peek_type(at);
		if (t == STAR)
		{
			at++;
		}
		else if (t == LBRACKET || t == LVEC || t == LBRACE)
		{
			at = skip_brackets(p, at);
			if (t == LVEC && p.peek_type(at) == AT_IDENT && p.peek(at).text == "@simd") at++;
		}
		else
		{
			break;
		}
	}
	if (p.peek_type(at) == QUESTION) at++;
	return p.peek_type(at) == RPAREN && can_start_unary_expr(p.peek_type(at + 1));
}

<*
 The offset just past the bracket that closes the one at offset `at`, or the
 offset of the end of the file when nothing closes it.
*>
fn uint skip_brackets(Parser* p, uint at) @local
{
	int depth = 0;
	while (true)
	{
		switch (p.peek_type(at))
		{
			case LPAREN: case LBRACKET: case LBRACE: case LVEC:
				depth++;
			case RPAREN: case RBRACKET: case RBRACE: case RVEC:
				depth--;
				if (depth <= 0) return at + 1;
			case EOF:
				return at;
			default:
				break;
		}
		at++;
	}
}

<* Emit an error and consume one token as an ERROR_EXPR; NONE at the end of the file. *>
fn NodeId parse_error_expr(Parser* p, String msg) @local
{
	p.error(msg);
	return p.error_node(ERROR_EXPR, p.advance());
}

<*
 Parse an expression binding at least as tightly as `min`.
 @param min : "the loosest precedence this call may consume"
*>
fn NodeId parse_expr(Parser* p, Prec min = Prec.LOWEST)
{
	if (!p.enter()) return parse_error_expr(p, "expression nests too deeply");
	defer p.leave();

	uint start = p.pos;
	NodeId lhs = parse_prefix_or_primary(p, min);

	return parse_expr_rest(p, lhs, start, min);
}

<*
 The postfix and binary operators that follow the already parsed operand `lhs`.

 `start` is the token `lhs` was parsed from. It is where every node built here
 begins: for a parenthesized operand that is the '(', which `lhs` itself does
 not cover.
*>
fn NodeId parse_expr_rest(Parser* p, NodeId lhs, uint start, Prec min)
{
	// Postfix operations bind tighter than any binary operator.
	lhs = parse_postfix(p, lhs, start);

	// Precedence climbing for binary / infix operators.
	while (!p.at_end())
	{
		TokenType op_type = p.peek_type();
		Prec prec = get_binary_prec(op_type);
		if (prec == Prec.LOWEST || prec < min) break;

		uint op_tok = p.advance();

		// As soon as an operator is consumed, a following '{' is not a statement block.
		bool saved_no_init = p.no_init_list;
		p.no_init_list = false;

		if (prec == Prec.ASSIGNMENT)
		{
			// Right-associative: recurse at the same precedence.
			NodeId rhs = parse_expr(p, Prec.ASSIGNMENT);
			p.no_init_list = saved_no_init;
			lhs = p.finish(ASSIGN, op_tok, start, lhs, rhs);
		}
		else if (prec == Prec.TERNARY)
		{
			if (op_type == QUESTION || op_type == CT_TERNARY)
			{
				NodeId then_expr = parse_expr(p, Prec.LOWEST);
				p.expect(COLON, "expected ':' in ternary expression");
				NodeId else_expr = parse_expr(p, Prec.TERNARY);
				p.no_init_list = saved_no_init;
				NodeId[<2>] range = p.ast.add_children({ lhs, then_expr, else_expr });
				lhs = p.finish(TERNARY, op_tok, start, range[0], range[1]);
			}
			else if (op_type == ELVIS)
			{
				NodeId rhs = parse_expr(p, Prec.TERNARY);
				p.no_init_list = saved_no_init;
				lhs = p.finish(ELVIS, op_tok, start, lhs, rhs);
			}
			else // QUESTQUEST
			{
				NodeId rhs = parse_expr(p, Prec.TERNARY);
				p.no_init_list = saved_no_init;
				lhs = p.finish(OPTELSE, op_tok, start, lhs, rhs);
			}
		}
		else
		{
			// Left-associative: recurse at one level higher.
			Prec next_prec = (Prec)((char)prec + 1);
			NodeId rhs = parse_expr(p, next_prec);
			p.no_init_list = saved_no_init;
			lhs = p.finish(BINARY, op_tok, start, lhs, rhs);
		}

		// Re-apply postfix operators to the newly created lhs (e.g. `(a + b).x` or `a + b[0]`).
		lhs = parse_postfix(p, lhs, start);
	}

	return lhs;
}

<* The operand of a cast to `type_node`; the cast begins at the '(' `first`. *>
fn NodeId parse_cast_operand(Parser* p, NodeId type_node, uint first) @local
{
	bool saved = p.no_init_list;
	p.no_init_list = false;
	NodeId operand = parse_expr(p, Prec.UNARY);
	p.no_init_list = saved;
	return p.finish(CAST, first, first, type_node, operand);
}

<* Parse prefix operators or primary expressions. *>
fn NodeId parse_prefix_or_primary(Parser* p, Prec min) @local
{
	uint first = p.pos;
	TokenType t = p.peek_type();

	// --- Unary prefix operators -----------------------------------------
	switch (t)
	{
		case AMP:
		case AND:
		case STAR:
		case PLUS:
		case MINUS:
		case BIT_NOT:
		case BIT_XOR:
		case BANG:
		case BANGBANG:
		case PLUSPLUS:
		case MINUSMINUS:
		{
			uint op = p.advance();
			bool saved = p.no_init_list;
			p.no_init_list = false;
			NodeId operand = parse_expr(p, Prec.UNARY);
			p.no_init_list = saved;
			return p.finish(UNARY, op, first, operand);
		}
		case ELLIPSIS:
		{
			uint op = p.advance();
			bool saved = p.no_init_list;
			p.no_init_list = false;
			NodeId operand = parse_expr(p, Prec.UNARY);
			p.no_init_list = saved;
			return p.finish(SPLAT, op, first, operand);
		}
		default:
			break;
	}

	// --- Try / Catch ----------------------------------------------------
	if (t == TRY)
	{
		uint kw = p.advance();
		NodeId operand = parse_try_catch_operand(p);
		return p.finish(TRY_EXPR, kw, first, operand);
	}
	if (t == CATCH)
	{
		uint kw = p.advance();
		NodeId operand = parse_try_catch_operand(p);
		return p.finish(CATCH_EXPR, kw, first, operand);
	}

	// --- Cast or Parenthesised expression -------------------------------
	if (t == LPAREN)
	{
		if (is_cast(p))
		{
			p.advance(); // consume '('
			NodeId type_node = parse_type(p);
			p.expect(RPAREN, "expected ')' after cast type");
			return parse_cast_operand(p, type_node, first);
		}
		// Regular parenthesized expression.
		p.advance(); // consume '('
		bool saved = p.no_init_list;
		p.no_init_list = false;
		NodeId inner = parse_expr(p, Prec.LOWEST);
		p.no_init_list = saved;
		p.expect(RPAREN, "expected ')'");
		// `((int))x`: as in c3c, a parenthesised expression that turns out to
		// be a type casts the operand that follows it.
		if (inner != NONE && p.ast.kind(inner).is_type() && can_start_unary_expr(p.peek_type()))
		{
			return parse_cast_operand(p, inner, first);
		}
		return inner;
	}

	// --- Initializer list -----------------------------------------------
	if (t == LBRACE)
	{
		if (p.no_init_list)
		{
			p.error("expected an expression");
			return p.error_node(ERROR_EXPR, p.pos);
		}
		return parse_initializer_list(p);
	}

	// --- Lambda ---------------------------------------------------------
	if (t == FUNC)
	{
		return parse_lambda(p);
	}

	// --- Identifiers, Literals, Builtins --------------------------------
	switch (t)
	{
		case TYPE_IDENT:
			return parse_type_as_expr(p, first);

		case IDENT:
		case CONST_IDENT:
		case AT_IDENT:
		case AT_TYPE_IDENT:
		case AT_CONST_IDENT:
		case HASH_IDENT:
		{
			// `std::io::Path` (qualified type) is a type expression, not a
			// plain path: its final segment decides. A plain `IDENT` is the
			// only one of this group that can even start such a chain (a
			// path through CONST_IDENT/AT_IDENT segments is never a type).
			if (t == IDENT && qualified_path_end(p, 0) != 0)
			{
				return parse_type_as_expr(p, first);
			}
			uint tok = p.advance();
			if (p.at(SCOPE))
			{
				return parse_path_rest(p, first);
			}
			return p.finish(IDENT, tok, first);
		}

		case CT_TYPE_IDENT:
			return parse_type_as_expr(p, first);

		case CT_IDENT:
		case CT_CONST_IDENT:
		{
			uint tok = p.advance();
			return p.finish(CT_IDENT_EXPR, tok, first);
		}

		case INTEGER:
			return p.finish(INT_LIT, p.advance(), first);
		case REAL:
			return p.finish(REAL_LIT, p.advance(), first);
		case CHAR_LITERAL:
			return p.finish(CHAR_LIT, p.advance(), first);
		case TRUE:
		case FALSE:
			return p.finish(BOOL_LIT, p.advance(), first);
		case NULL:
			return p.finish(NULL_LIT, p.advance(), first);

		case STRING:
		{
			uint tok = p.advance();
			while (p.at(STRING)) p.advance();
			return p.finish(STRING_LIT, tok, first);
		}

		case BYTES:
		{
			uint tok = p.advance();
			while (p.at(BYTES)) p.advance();
			return p.finish(BYTES_LIT, tok, first);
		}

		case BUILTIN:
		{
			uint tok = p.advance();
			if (p.at(IDENT) || p.at(CONST_IDENT)) p.advance();
			return p.finish(BUILTIN_EXPR, tok, first);
		}

		case CT_TYPEOF:
		case CT_TYPEFROM:
			return parse_type_as_expr(p, first);

		case LENGTHOF:
		{
			uint kw = p.advance();
			p.expect(LPAREN, "expected '(' after 'lengthof'");
			bool saved_len = p.no_init_list;
			p.no_init_list = false;
			NodeId operand = parse_expr(p, Prec.LOWEST);
			p.no_init_list = saved_len;
			p.expect(RPAREN, "expected ')' after 'lengthof'");
			return p.finish(BUILTIN_EXPR, kw, first, operand);
		}

		case CT_DEFINED:
		{
			// `$defined '(' decl_or_expr (',' decl_or_expr)* ')'`: unlike a
			// generic builtin, $defined's arguments can themselves be
			// declarations (`$defined(int x = 12.0)`), not just
			// expressions -- the generic postfix CALL's `parse_call_arg`
			// doesn't know that shape, so this needs its own argument
			// loop.
			uint tok = p.advance();
			NodeId callee = p.finish(CT_IDENT_EXPR, tok, first);
			p.expect(LPAREN, "expected '(' after '$defined'");
			bool saved_def = p.no_init_list;
			p.no_init_list = false;
			List{NodeId} dargs;
			dargs.tinit();
			dargs.push(callee);
			if (!p.at(RPAREN))
			{
				dargs.push(parse_decl_or_expr(p));
				while (p.match(COMMA))
				{
					if (p.at(RPAREN)) break;
					dargs.push(parse_decl_or_expr(p));
				}
			}
			p.no_init_list = saved_def;
			p.expect(RPAREN, "expected ')' after '$defined'");
			NodeId[<2>] range = p.ast.add_children(dargs.to_tarray());
			return p.finish(CALL, tok, first, range[0], range[1]);
		}

		case CT_VAARG:
		case CT_EMBED:
		case CT_FEATURE:
		case CT_FEAT:
		case CT_EVAL:
		case CT_STRINGIFY:
		case CT_REFLECT:
		{
			// `$embed '(' constant_expr (',' constant_expr)? ')'` has no
			// shape of its own beyond a plain call: filename and optional
			// length are both just arguments, same as $eval/$feature/etc.
			uint tok = p.advance();
			return p.finish(CT_IDENT_EXPR, tok, first);
		}

		default:
			if (is_base_type(t))
			{
				return parse_type_as_expr(p, first);
			}
			return parse_error_expr(p, "expected an expression");
	}
}

<*
 A type used in expression position: `type ('::' property)?`, matching the
 real compiler's `parse_type_expression_with_path` / `parse_type_expr`.
 `parse_type` (parse_type.c3) already consumes the type's own suffixes,
 including a `{...}` generic-argument list (`List{int}`, `Foo{Bar{Baz,4},2}`)
 -- that is NOT this function's job to special-case, it falls out of calling
 `parse_type` here instead of treating the primary as a bare leaf. The one
 piece belonging to expression grammar is the trailing `::property` (a type
 property access -- `int::max`, `$Type::kind`, `$Typeof(x)::inner`), reusing
 MEMBER_ACCESS's shape with the `::` token standing in for `.`.
*>
fn NodeId parse_type_as_expr(Parser* p, uint first) @local
{
	return parse_type_property(p, parse_type(p), first);
}

<*
 The expression that begins with the type `type_node`, parsed from token
 `first`. For a caller that read a type expecting a declaration and found
 none, so that nothing has to be parsed twice.
*>
fn NodeId parse_expr_after_type(Parser* p, NodeId type_node, uint first, Prec min)
{
	return parse_expr_rest(p, parse_type_property(p, type_node, first), first, min);
}

<* The optional `::property` after a type used as an expression. *>
fn NodeId parse_type_property(Parser* p, NodeId type_node, uint first) @local
{
	if (!p.at(SCOPE)) return type_node;

	uint scope_tok = p.advance();
	if (is_access_ident(p.peek_type()))
	{
		uint name_tok = p.advance();
		NodeId name_node = p.finish(IDENT, name_tok, name_tok);
		return p.finish(MEMBER_ACCESS, scope_tok, first, type_node, name_node);
	}
	NodeId err = parse_error_expr(p, "expected a type property after '::'");
	return p.finish(MEMBER_ACCESS, scope_tok, first, type_node, err);
}

<* True when the cursor starts a type (for `parse_decl_or_expr`'s declaration branch). *>
fn bool looks_like_decl_or_expr_type_start(Parser* p) @local
{
	TokenType t = p.peek_type();
	if (is_base_type(t)) return true;
	if (t == TYPE_IDENT || t == CT_TYPEOF || t == CT_TYPEFROM || t == CT_TYPE_IDENT) return true;
	if (t == IDENT) return qualified_path_end(p, 0) != 0;
	return false;
}

<*
 `decl_or_expr ::= var_decl | optional_type local_decl_after_type | expr`
 (grammar.y) -- used inside `$defined(...)`'s argument list, where a plain
 `expr` argument and a one-off local declaration (`$defined(int x = 12)`,
 asking "would this declaration type-check") are both legal. `var_decl`
 (the `var` keyword) and the type-prefixed form are tried first since both
 commit textually to a type/name before any possible `=`; if the
 type-prefixed attempt turns out not to be followed by a name after all,
 it backtracks to plain expression parsing, same pattern as this file's
 cast-vs-grouped-expression disambiguation.
*>
fn NodeId parse_decl_or_expr(Parser* p) @local
{
	uint first = p.pos;
	if (p.at(VAR))
	{
		p.advance();
		uint name_tok = p.pos;
		TokenType name_type = p.peek_type();
		bool has_name = p.at(IDENT) || p.at(CT_IDENT) || p.at(CT_TYPE_IDENT);
		if (has_name)
		{
			p.advance();
		}
		else
		{
			p.error("expected a name after 'var'");
		}
		NodeId init = NONE;
		if (p.match(EQ))
		{
			init = name_type == CT_TYPE_IDENT ? parse_type(p) : parse_expr(p, Prec.LOWEST);
		}
		return p.finish(VAR_DECL, has_name ? name_tok : first, first, NONE, init);
	}

	if (looks_like_decl_or_expr_type_start(p))
	{
		uint type_first = p.pos;
		NodeId type_node = parse_type(p);
		if (p.at(IDENT) || p.at(CT_IDENT))
		{
			uint name_tok = p.advance();
			NodeId init = NONE;
			if (p.match(EQ)) init = parse_expr(p, Prec.LOWEST);
			return p.finish(VAR_DECL, name_tok, first, type_node, init);
		}
		// No name: the type is the start of an expression.
		return parse_expr_after_type(p, type_node, type_first, Prec.LOWEST);
	}

	return parse_expr(p, Prec.LOWEST);
}

<* Consume '::' segments and return a PATH node spanning from `first`. *>
fn NodeId parse_path_rest(Parser* p, uint first) @local
{
	uint last_id = first;
	while (p.match(SCOPE))
	{
		TokenType tt = p.peek_type();
		if (tt == IDENT || tt == CONST_IDENT || tt == TYPE_IDENT ||
		    tt == AT_IDENT || tt == AT_TYPE_IDENT || tt == AT_CONST_IDENT)
		{
			last_id = p.advance();
		}
		else
		{
			p.error("expected an identifier after '::'");
			break;
		}
	}
	return p.finish(PATH, first, first);
}

<*
 `'[' expr ']' | '[' expr ('..'|':') expr? ']' | '[' ('..'|':') expr? ']'`:
 a plain subscript, or a slice in either range (`..`) or length (`:`)
 spelling, with either bound optional. Shared by the regular postfix `[`
 and the `.[...]` deref-subscript (`str.[:len]` combines both: a
 deref-subscript that is also a length-slice). The cursor must be at the
 `[`.
*>
fn NodeId parse_subscript_or_slice(Parser* p, NodeId lhs, uint first) @local
{
	uint bracket = p.advance();
	bool saved = p.no_init_list;
	p.no_init_list = false;

	if (p.match(DOTDOT) || p.match(COLON))
	{
		// Slice with omitted low: `[..high]`, `[..]`, `[:len]` (a
		// length-range, grammar.y's `':' range_loc`).
		NodeId high = p.at(RBRACKET) ? NONE : parse_expr(p, Prec.LOWEST);
		p.expect(RBRACKET, "expected ']' after slice");
		p.no_init_list = saved;
		NodeId[<2>] range = p.ast.add_children({ lhs, NONE, high });
		return p.finish(SLICE, bracket, first, range[0], range[1]);
	}
	NodeId first_idx = parse_expr(p, Prec.LOWEST);
	if (p.match(DOTDOT) || p.match(COLON))
	{
		// Slice with low: `[low..high]` or `[low..]`
		NodeId high = p.at(RBRACKET) ? NONE : parse_expr(p, Prec.LOWEST);
		p.expect(RBRACKET, "expected ']' after slice");
		p.no_init_list = saved;
		NodeId[<2>] range = p.ast.add_children({ lhs, first_idx, high });
		return p.finish(SLICE, bracket, first, range[0], range[1]);
	}
	// Single index subscript: `[index]`
	p.expect(RBRACKET, "expected ']' after subscript");
	p.no_init_list = saved;
	return p.finish(SUBSCRIPT, bracket, first, lhs, first_idx);
}

<* Parse postfix operations: subscripts, slices, calls, member access, ++, --, !, !!. *>
fn NodeId parse_postfix(Parser* p, NodeId lhs, uint first) @local
{
	while (!p.at_end())
	{
		TokenType t = p.peek_type();

		if (t == LBRACKET)
		{
			lhs = parse_subscript_or_slice(p, lhs, first);
		}
		else if (t == LPAREN)
		{
			uint lparen = p.advance();
			bool saved = p.no_init_list;
			p.no_init_list = false;

			List{NodeId} args;
			args.tinit();
			args.push(lhs); // callee is child 0

			while (!p.at(RPAREN) && !p.at(EOS) && !p.at_end())
			{
				NodeId arg = parse_call_arg(p);
				args.push(arg);
				if (!p.match(COMMA)) break;
			}
			if (p.match(EOS))
			{
				// `call_arg_list ::= opt_arg_list (';' parameters)?`: typed
				// block-parameter declarations for a trailing macro body,
				// e.g. `@loop_over_addresses(ai; NativeSocket sockfd, ...)
				// { ... }` in lib/std/net/tcp.c3. Shares parse_decl.c3's
				// parameter grammar; the PARAM children are told apart from
				// plain argument expressions by kind, same as everywhere
				// else a flat child list mixes kinds.
				foreach (param : parse_param_list(p)) args.push(param);
			}
			p.expect(RPAREN, "expected ')' after call arguments");
			p.no_init_list = saved;

			// `opt_call_attributes ::= (AT_INLINE | AT_PURE | AT_NOINLINE)*`
			// (grammar.y) -- these are plain AT_IDENT tokens, not their own
			// TokenType, so any text is accepted here; being permissive on
			// the exact name costs nothing and this parser never validates
			// attribute names anyway. Each becomes a leaf child so the
			// AT_IDENT token is still owned by a node of its own.
			while (p.at(AT_IDENT))
			{
				uint attr_first = p.pos;
				uint attr_tok = p.advance();
				args.push(p.finish(CT_IDENT_EXPR, attr_tok, attr_first));
			}

			// Trailing compound statement / block (e.g. `@pool() { ... }`).
			//
			// no_init_list must be false while parsing the block's own
			// body: it only needs to be true (if it is) for the call's
			// *own* controlling position -- e.g. a call used as a bare
			// expression-statement, where a `{` right after the call must
			// read as this trailing block rather than an ambiguous
			// initializer list. That doesn't apply to anything parsed
			// *inside* the block: `@stack_mem(2048; Allocator mem) {
			// ... return { .offset = ... }; ... };` has a brace
			// initializer list nested in a `return` deep inside the body,
			// and the no_init_list=true from the outer statement must not
			// leak down into it. Restoring `saved` only after parse_block
			// returns (as every other call in this file does around its
			// own sub-parses) leaves it leaked for the whole body.
			if (p.at(LBRACE))
			{
				bool saved_block = p.no_init_list;
				p.no_init_list = false;
				NodeId block = parse_block(p);
				p.no_init_list = saved_block;
				args.push(block);
			}

			NodeId[<2>] range = p.ast.add_children(args.to_tarray());
			lhs = p.finish(CALL, lparen, first, range[0], range[1]);
		}
		else if (t == LBRACE)
		{
			// `base_expr generic_expr` (grammar.y): an explicit generic
			// instantiation of a non-type primary, e.g.
			// `clamp_length{$Typeof(self)}(self, min, max)`. A TYPE_IDENT
			// primary's own `{...}` is handled inside parse_type instead
			// (TYPE_GENERIC) and never reaches here, since parse_type
			// already consumed it before returning to parse_postfix.
			uint brace = p.advance();
			bool saved = p.no_init_list;
			p.no_init_list = false;

			List{NodeId} gargs;
			gargs.tinit();
			gargs.push(lhs);
			if (!p.at(RBRACE))
			{
				gargs.push(parse_expr(p, Prec.LOWEST));
				while (p.match(COMMA))
				{
					if (p.at(RBRACE)) break;
					gargs.push(parse_expr(p, Prec.LOWEST));
				}
			}
			p.expect(RBRACE, "expected '}' after generic arguments");
			p.no_init_list = saved;

			NodeId[<2>] range = p.ast.add_children(gargs.to_tarray());
			lhs = p.finish(CT_CALL, brace, first, range[0], range[1]);
		}
		else if (t == DOT)
		{
			uint dot = p.advance();
			if (p.at(LBRACKET))
			{
				// `.[expr]` / `.[low..high]` / `.[:len]` (grammar.y's
				// deref_subscript, which can itself be a slice -- e.g.
				// `str.[:len]`): the deref-vs-not distinction is a
				// semantic nuance this parser does not track, so this is
				// just a subscript/slice on `lhs`.
				lhs = parse_subscript_or_slice(p, lhs, first);
			}
			else if (p.at(CT_EVAL))
			{
				// `.$eval(expr)` (grammar.y's access_ident alternative): a
				// dynamically-named member access.
				NodeId name = parse_eval_name(p);
				lhs = p.finish(MEMBER_ACCESS, dot, first, lhs, name);
			}
			else if (is_access_ident(p.peek_type()))
			{
				uint name_tok = p.advance();
				NodeId id_node = p.finish(IDENT, name_tok, name_tok);
				lhs = p.finish(MEMBER_ACCESS, dot, first, lhs, id_node);
			}
			else
			{
				NodeId err = parse_error_expr(p, "expected member name after '.'");
				lhs = p.finish(MEMBER_ACCESS, dot, first, lhs, err);
			}
		}
		else if (t == PLUSPLUS || t == MINUSMINUS || t == BIT_NOT)
		{
			uint op = p.advance();
			lhs = p.finish(POSTFIX, op, first, lhs);
		}
		else if (t == BANG)
		{
			uint op = p.advance();
			lhs = p.finish(RETHROW, op, first, lhs);
		}
		else if (t == BANGBANG)
		{
			uint op = p.advance();
			lhs = p.finish(FORCE_UNWRAP, op, first, lhs);
		}
		else
		{
			break;
		}
	}
	return lhs;
}

<*
 `$eval(expr)` standing for a name, after a '.' or before the ':' of a named
 argument: a CALL of the `$eval` leaf. The parentheses are part of this form,
 not a postfix call that further operators could follow.
*>
fn NodeId parse_eval_name(Parser* p) @local
{
	uint first = p.pos;
	uint eval_tok = p.advance();
	NodeId eval_leaf = p.finish(CT_IDENT_EXPR, eval_tok, first);
	p.expect(LPAREN, "expected '(' after '$eval'");
	bool saved = p.no_init_list;
	p.no_init_list = false;
	NodeId inner = parse_expr(p, Prec.LOWEST);
	p.no_init_list = saved;
	p.expect(RPAREN, "expected ')' after '$eval'");
	NodeId[<2>] range = p.ast.add_children({ eval_leaf, inner });
	return p.finish(CALL, eval_tok, first, range[0], range[1]);
}

<* Parse one argument in a call argument list. *>
fn NodeId parse_call_arg(Parser* p) @local
{
	uint first = p.pos;

	// Named argument: `foo: expr` or `foo = expr` or `.foo = expr`
	if (p.at(DOT))
	{
		uint dot = p.advance();
		if (p.at(CT_EVAL) || is_access_ident(p.peek_type()))
		{
			NodeId id_node;
			if (p.at(CT_EVAL))
			{
				id_node = parse_eval_name(p);
			}
			else
			{
				uint id_tok = p.advance();
				id_node = p.finish(IDENT, id_tok, id_tok);
			}
			if (p.match(EQ))
			{
				NodeId val = parse_expr(p, Prec.LOWEST);
				return p.finish(ARG, dot, first, id_node, val);
			}
			return id_node;
		}
		p.error("expected identifier after '.'");
		return p.error_node(ERROR_EXPR, dot);
	}

	// `$eval("name"): expr`, a computed argument name.
	if (p.at(CT_EVAL) && p.peek_type(1) == LPAREN && p.peek_type(skip_brackets(p, 1)) == COLON)
	{
		NodeId name = parse_eval_name(p);
		uint colon = p.advance();
		NodeId val = parse_expr(p, Prec.LOWEST);
		return p.finish(ARG, colon, first, name, val);
	}

	// Named argument: `arg_name ':' expr` -- grammar.y's arg_name is IDENT,
	// CT_TYPE_IDENT, HASH_IDENT or CT_IDENT (e.g. `mem::load(bytes, $align: 1)`).
	TokenType nt = p.peek_type();
	if ((nt == IDENT || nt == CT_TYPE_IDENT || nt == HASH_IDENT || nt == CT_IDENT)
		&& (p.peek_type(1) == COLON || p.peek_type(1) == EQ))
	{
		uint id_tok = p.advance();
		uint op_tok = p.advance();
		NodeId id_node = p.finish(IDENT, id_tok, id_tok);
		NodeId val = parse_expr(p, Prec.LOWEST);
		return p.finish(ARG, op_tok, first, id_node, val);
	}

	return parse_expr(p, Prec.LOWEST);
}

<*
 One or more chained `.field` / `[index]` / `[low..high]` designator
 segments (grammar.y's `param_path`), e.g. `.c[0..1]`. The first segment
 has no preceding object (a bare `.field` is just that field's IDENT leaf,
 a bare `[idx]` is just the index expression); each later segment wraps
 the chain so far in MEMBER_ACCESS or SUBSCRIPT.
*>
fn NodeId parse_designator_path(Parser* p, uint elem_first) @local
{
	NodeId target = NONE;
	while (true)
	{
		if (p.at(DOT))
		{
			uint dot = p.advance();
			NodeId id_node;
			if (p.at(CT_EVAL))
			{
				id_node = parse_eval_name(p);
			}
			else if (is_access_ident(p.peek_type()))
			{
				uint id_tok = p.advance();
				id_node = p.finish(IDENT, id_tok, id_tok);
			}
			else
			{
				p.error("expected identifier after '.'");
				return target == NONE ? p.error_node(ERROR_EXPR, dot) : target;
			}
			target = target == NONE ? id_node : p.finish(MEMBER_ACCESS, dot, elem_first, target, id_node);
		}
		else if (p.at(LBRACKET))
		{
			uint lbrack = p.advance();
			uint low_first = p.pos;
			NodeId idx = parse_expr(p, Prec.LOWEST);
			if (p.at(DOTDOT))
			{
				uint dots = p.advance();
				NodeId high = parse_expr(p, Prec.LOWEST);
				idx = p.finish(RANGE, dots, low_first, idx, high);
			}
			p.expect(RBRACKET, "expected ']' after index designator");
			target = target == NONE ? idx : p.finish(SUBSCRIPT, lbrack, elem_first, target, idx);
		}
		else
		{
			break;
		}
	}
	return target;
}

<* Parse an initializer list `{ ... }`. *>
fn NodeId parse_initializer_list(Parser* p) @local
{
	uint first = p.pos;
	p.advance(); // consume '{'
	bool saved = p.no_init_list;
	p.no_init_list = false;

	List{NodeId} elems;
	elems.tinit();

	while (!p.at(RBRACE) && !p.at_end())
	{
		uint elem_first = p.pos;
		if (p.at(DOT) || p.at(LBRACKET))
		{
			// `param_path '=' expr | param_path` (grammar.y), where
			// `param_path` is one or more chained `.field` / `[index]` /
			// `[low..high]` segments -- e.g. `.c[0..1] = 7`. The value is
			// optional, same as a named call argument (`{.flag1}` is a
			// real shorthand in the corpus, vs. `{.flag1 = true}`).
			NodeId target = parse_designator_path(p, elem_first);
			if (p.match(EQ))
			{
				NodeId val = parse_expr(p, Prec.LOWEST);
				elems.push(p.finish(ASSIGN, elem_first, elem_first, target, val));
			}
			else
			{
				elems.push(target);
			}
		}
		else if (p.peek_type() == IDENT && p.peek_type(1) == COLON)
		{
			// `name: expr` named element
			uint id_tok = p.advance();
			uint colon = p.advance();
			NodeId id_node = p.finish(IDENT, id_tok, id_tok);
			NodeId val = parse_expr(p, Prec.LOWEST);
			NodeId arg = p.finish(ARG, colon, elem_first, id_node, val);
			elems.push(arg);
		}
		else
		{
			NodeId elem = parse_expr(p, Prec.LOWEST);
			elems.push(elem);
		}

		if (!p.match(COMMA)) break;
	}

	p.no_init_list = saved;
	p.expect(RBRACE, "expected '}' after initializer list");
	NodeId[<2>] range = p.ast.add_children(elems.to_tarray());
	return p.finish(INIT_LIST, first, first, range[0], range[1]);
}

<* Parse a lambda expression `fn <type> ( params ) => expr` or `{ body }`. *>
fn NodeId parse_lambda(Parser* p) @local
{
	uint first = p.pos;
	p.advance(); // consume 'fn'

	NodeId ret_type = NONE;
	if (!p.at(LPAREN))
	{
		ret_type = parse_type(p);
	}

	p.expect(LPAREN, "expected '(' for lambda parameters");
	List{NodeId} sig_kids;
	sig_kids.tinit();
	sig_kids.push(ret_type);

	while (!p.at(RPAREN) && !p.at_end())
	{
		uint p_first = p.pos;
		if (p.peek_type() == IDENT && (p.peek_type(1) == COMMA || p.peek_type(1) == RPAREN))
		{
			// Inferred lambda parameter without explicit type.
			uint name_tok = p.advance();
			// PARAM is list-bearing: children = [type, default, attrs...].
			// See parse_decl.c3's parse_param, which defines this shape -- a
			// lambda parameter is the same node kind as an ordinary one.
			NodeId[<2>] inferred_range = p.ast.add_children({ NONE, NONE });
			NodeId param = p.finish(PARAM, name_tok, p_first, inferred_range[0], inferred_range[1]);
			sig_kids.push(param);
		}
		else
		{
			NodeId p_type = parse_type(p);
			uint name_tok = p.ast.node(p_type).tok;
			if (p.at(IDENT))
			{
				name_tok = p.advance();
			}
			NodeId p_def = NONE;
			if (p.match(EQ))
			{
				p_def = parse_expr(p, Prec.LOWEST);
			}
			NodeId[<2>] param_range = p.ast.add_children({ p_type, p_def });
			NodeId param = p.finish(PARAM, name_tok, p_first, param_range[0], param_range[1]);
			sig_kids.push(param);
		}

		if (!p.match(COMMA)) break;
	}
	p.expect(RPAREN, "expected ')' after lambda parameters");

	// `lambda_decl ::= FN maybe_optional_type fn_parameter_list
	// opt_attributes` (grammar.y): `fn void() @tag("x") { ... }` is a real
	// corpus shape. Attributes land in SIGNATURE's children alongside the
	// params, same as parse_decl.c3's build_signature -- told apart from
	// PARAM entries by kind.
	foreach (attr : parse_attributes(p)) sig_kids.push(attr);

	NodeId[<2>] sig_range = p.ast.add_children(sig_kids.to_tarray());
	NodeId sig = p.finish(SIGNATURE, first, first, sig_range[0], sig_range[1]);

	NodeId body = NONE;
	if (p.match(IMPLIES))
	{
		// `=> expr` body at TERNARY precedence.
		body = parse_expr(p, Prec.TERNARY);
	}
	else if (p.at(LBRACE))
	{
		// `{ body }` compound statement.
		body = parse_block(p);
	}
	else
	{
		body = parse_error_expr(p, "expected '=>' or '{' for lambda body");
	}

	NodeId[<2>] lam_range = p.ast.add_children({ sig, body });
	return p.finish(LAMBDA, first, first, lam_range[0], lam_range[1]);
}

<* Parse the operand of a try or catch expression. *>
fn NodeId parse_try_catch_operand(Parser* p) @local
{
	uint first = p.pos;
	if (p.peek_type() == IDENT && p.peek_type(1) == EQ)
	{
		uint name_tok = p.advance();
		NodeId id_node = p.finish(IDENT, name_tok, name_tok);
		uint eq = p.advance();
		NodeId rhs = parse_expr(p, Prec.RELATIONAL);
		return p.finish(ASSIGN, eq, first, id_node, rhs);
	}

	return parse_expr(p, Prec.RELATIONAL);
}
