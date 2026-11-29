<* Statement grammar; see c3c's resources/grammar/grammar.y. *>
module c3::parser;

import c3::lexer;
import std::collections::list;

<*
 Parse one statement.

 A declaration with several declarators (`int a, b;`) is several VAR_DECL
 statements. A caller collecting a statement list passes it as `list`: all
 but the last are pushed there and the last is returned. Where there is room
 for one node only, they come back wrapped in a brace-less BLOCK.
*>
fn NodeId parse_stmt(Parser* p, List{NodeId}* list = null)
{
	uint start = p.pos;
	NodeId mark = (NodeId)p.ast.len();
	NodeId stmt = dispatch_stmt(p, list);
	return p.adopt(stmt, ERROR_STMT, mark, start);
}

<*
 Parse the next statement of a list into `out`. Always moves the cursor, so
 every statement loop ends: a token no statement can start with is skipped
 and becomes an ERROR_STMT of its own.
*>
fn void collect_stmt(Parser* p, List{NodeId}* out) @local
{
	uint before = p.pos;
	NodeId stmt = parse_stmt(p, out);
	if (p.pos == before)
	{
		p.advance();
		if (stmt == NONE) stmt = p.error_node(ERROR_STMT, before);
	}
	if (stmt != NONE) out.push(stmt);
}

fn NodeId dispatch_stmt(Parser* p, List{NodeId}* list) @local
{
	if (p.at_end())
	{
		p.error("expected a statement before end of file");
		return NONE;
	}
	if (!p.enter()) return p.sync_stmt();
	defer p.leave();
	uint first = p.pos;
	switch (p.peek_type())
	{
		case LBRACE: return parse_block(p);
		case EOS: return p.finish(EMPTY_STMT, p.advance(), first);
		case VAR: return parse_var_stmt(p);
		case CONST: return parse_local_const_stmt(p);
		case STATIC: case TLOCAL: return parse_decl_stmt(p, list);
		case RETURN: return parse_return_stmt(p);
		case IF: return parse_if_stmt(p);
		case WHILE: return parse_while_stmt(p);
		case DO: return parse_do_stmt(p);
		case FOR: return parse_for_stmt(p);
		case FOREACH: return parse_foreach_stmt(p, false);
		case FOREACH_R: return parse_foreach_stmt(p, true);
		case SWITCH: return parse_switch_stmt(p);
		case CASE: return parse_case_stmt(p);
		case DEFAULT: return parse_default_stmt(p);
		case NEXTCASE: return parse_nextcase_stmt(p);
		case BREAK: return parse_jump_stmt(p, BREAK);
		case CONTINUE: return parse_jump_stmt(p, CONTINUE);
		case DEFER: return parse_defer_stmt(p);
		case ASSERT: return parse_assert_stmt(p);
		case ASM: return parse_asm_stmt(p);
		case CT_IF: return parse_ct_if_stmt(p);
		case CT_SWITCH: return parse_ct_switch_stmt(p);
		case CT_FOR: return parse_ct_for_stmt(p);
		case CT_FOREACH: return parse_ct_foreach_stmt(p);
		case CT_ECHO: return parse_ct_line_stmt(p, CT_ECHO);
		case CT_ASSERT: return parse_ct_line_stmt(p, CT_ASSERT);
		case CT_ERROR: return parse_ct_line_stmt(p, CT_ERROR);
		case CT_EXPAND: return parse_ct_line_stmt(p, CT_EXPAND);
		case CT_TYPE_IDENT:
			if (p.peek_type(1) == EQ) return parse_ct_type_stmt(p);
			return parse_decl_stmt(p, list);
		default:
			if (p.peek_type() == CONST_IDENT && p.peek_type(1) == COLON)
			{
				return parse_label(p);
			}
			if (looks_like_local_decl(p)) return parse_decl_stmt(p, list);
			if (is_expr_start(p.peek_type())) return parse_expr_stmt(p);
			p.error("expected a statement");
			return p.sync_stmt();
	}
}

fn bool looks_like_local_decl(Parser* p) @local
{
	TokenType first = p.peek_type();
	if (is_local_decl_start(first))
	{
		if (first == TYPE_IDENT)
		{
			uint after = skip_type_lookahead_suffixes(p, 1, true);
			if (p.peek_type(after) == DOT || p.peek_type(after) == SCOPE) return false;
		}
		// A built-in or unqualified type followed by :: is a type property
		// expression (int::max), not a local declaration.
		// Otherwise preserve the parser's original type-start dispatch. The
		// type parser owns the suffix grammar (including arrays and vectors),
		// so trying to infer that suffix here would misclassify valid forms.
		return p.peek_type(1) != SCOPE;
	}
	if (first == CT_TYPEFROM || first == CT_TYPEOF)
	{
		if (p.peek_type(1) != LPAREN) return false;
		uint at = 2; int depth = 1;
		while (depth > 0 && p.peek_type(at) != EOF)
		{
			if (p.peek_type(at) == LPAREN) depth++;
			if (p.peek_type(at) == RPAREN) depth--;
			at++;
		}
		if (depth != 0) return false;
		at = skip_type_lookahead_suffixes(p, at, false);
		return p.peek_type(at) == IDENT || p.peek_type(at) == CT_IDENT;
	}
	uint at = qualified_path_end(p, 0);
	if (at == 0) return false;
	at = skip_type_lookahead_suffixes(p, at, true);
	return p.peek_type(at) == IDENT || p.peek_type(at) == CT_IDENT;
}

<* Advance a lookahead index past generic arguments and ordinary type suffixes. *>
fn uint skip_type_lookahead_suffixes(Parser* p, uint at, bool allow_generic) @local
{
	if (allow_generic && p.peek_type(at) == LBRACE)
	{
		int braces = 1; at++;
		while (braces > 0 && p.peek_type(at) != EOF)
		{
			if (p.peek_type(at) == LBRACE) braces++;
			if (p.peek_type(at) == RBRACE) braces--;
			at++;
		}
		if (braces != 0) return at;
	}
	while (true)
	{
		TokenType suffix = p.peek_type(at);
		if (suffix == STAR || suffix == QUESTION)
		{
			at++;
			continue;
		}
		if (suffix == LBRACKET)
		{
			int brackets = 1; at++;
			while (brackets > 0 && p.peek_type(at) != EOF)
			{
				if (p.peek_type(at) == LBRACKET) brackets++;
				if (p.peek_type(at) == RBRACKET) brackets--;
				at++;
			}
			if (brackets != 0) return at;
			continue;
		}
		if (suffix == LVEC)
		{
			at++;
			while (p.peek_type(at) != RVEC && p.peek_type(at) != EOF) at++;
			if (p.peek_type(at) != RVEC) return at;
			at++;
			if (p.peek_type(at) == AT_IDENT && p.peek(at).text == "@simd") at++;
			continue;
		}
		break;
	}
	return at;
}

fn bool is_expr_start(TokenType t) @local
{
	switch (t)
	{
		case IDENT: case CONST_IDENT: case TYPE_IDENT: case CT_IDENT: case INTEGER: case REAL:
		case STRING: case CHAR_LITERAL: case BYTES: case TRUE: case FALSE: case NULL:
		case LPAREN: case AMP: case AND: case STAR: case BIT_NOT: case BIT_XOR:
		case BANG: case BANGBANG: case PLUS: case MINUS: case PLUSPLUS: case MINUSMINUS:
		case ELLIPSIS: case AT_IDENT: case AT_TYPE_IDENT: case AT_CONST_IDENT:
		case HASH_IDENT: case BUILTIN: case FUNC: case CT_DEFINED: case CT_EMBED:
		case CT_FEATURE: case CT_FEAT: case CT_EVAL: case CT_STRINGIFY: case CT_REFLECT:
		case CT_TYPEOF: case CT_TYPEFROM: case LENGTHOF: case TRY: case CATCH:
			return true;
		default:
			// A base type reaches here only when the dispatcher already
			// ruled out a declaration (peek(1) != SCOPE): `int::max` is a
			// type-property expression, which parse_prefix_or_primary
			// already knows how to parse via parse_path_rest.
			return is_base_type(t);
	}
}

fn NodeId parse_block(Parser* p)
{
	if (!p.enter()) return p.sync_stmt();
	defer p.leave();
	uint first = p.pos;
	uint brace = p.pos;
	if (!p.expect(LBRACE, "expected '{'")) return p.sync_stmt();
	List{NodeId} kids;
	kids.tinit();
	while (!p.at_end() && !p.at(RBRACE))
	{
		collect_stmt(p, &kids);
	}
	p.expect(RBRACE, "expected '}'");
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	return p.finish(BLOCK, brace, first, range[0], range[1]);
}

fn bool is_local_decl_start(TokenType t)
{
	switch (t)
	{
		case VOID: case BOOL: case CHAR: case ICHAR: case SHORT: case USHORT:
		case INT: case UINT: case LONG: case ULONG: case INT128: case UINT128:
		case FLOAT: case DOUBLE: case FLOAT16: case BFLOAT: case FLOAT128:
		case IPTR: case UPTR: case ISZ: case USZ: case FAULT: case ANY:
		case TYPEID: case UNTYPEDLIST: case TYPE_IDENT:
			return true;
		default: return false;
	}
}

fn NodeId parse_var_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	uint name = p.pos;
	if (!p.at(IDENT) && !p.at(CT_IDENT) && !p.at(CT_TYPE_IDENT))
	{
		p.error("expected a variable name"); return p.sync_stmt();
	}
	bool ct_type = p.at(CT_TYPE_IDENT);
	bool ct_name = p.at(CT_IDENT);
	name = p.advance();
	if (!ct_type && !ct_name) skip_stmt_attributes(p);
	NodeId init = NONE;
	if (p.match(EQ)) { init = parse_expr(p); }
	else if (!ct_type && !ct_name) { p.error("expected '=' in variable declaration"); return p.sync_stmt(); }
	if (!p.expect(EOS, "expected ';'")) return p.sync_stmt();
	return p.finish(VAR_DECL, name, first, NONE, init);
}

<*
 `(static|tlocal)? TYPE name = init, name2 = init2, ...;`: one VAR_DECL per
 declarator. Only the first has the type (a node has one parent) and starts at
 the start of the statement; the later ones start at their name. The last one
 ends with the ';'. See `parse_stmt` for `list`.
*>
fn NodeId parse_decl_stmt(Parser* p, List{NodeId}* list) @local
{
	uint stmt_first = p.pos;
	if (!p.match(STATIC)) p.match(TLOCAL);
	List{NodeId} decls; decls.tinit();
	NodeId ty = parse_type(p);
	uint first = stmt_first;
	while (true)
	{
		uint name = p.pos;
		if (!p.at(IDENT) && !p.at(CT_IDENT)) { p.error("expected a local name"); return p.sync_stmt(); }
		p.advance();
		skip_stmt_attributes(p);
		NodeId init = NONE;
		if (p.match(EQ)) init = parse_expr(p);
		if (!p.at(COMMA))
		{
			if (!p.expect(EOS, "expected ';'")) return p.sync_stmt();
			decls.push(p.finish(VAR_DECL, name, first, ty, init));
			break;
		}
		decls.push(p.finish(VAR_DECL, name, first, ty, init));
		p.advance();
		ty = NONE;
		first = p.pos;
	}
	if (decls.len() == 1) return decls[0];
	if (!list)
	{
		NodeId[<2>] range = p.ast.add_children(decls.to_tarray());
		return p.finish(BLOCK, stmt_first, stmt_first, range[0], range[1]);
	}
	for (sz i = 0; i < decls.len() - 1; i++) list.push(decls[i]);
	return decls[decls.len() - 1];
}

fn NodeId parse_local_const_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); NodeId ty = NONE;
	if (!p.at(CONST_IDENT)) ty = parse_type(p);
	uint name = p.pos;
	if (!p.at(CONST_IDENT)) { p.error("expected a constant name"); return p.sync_stmt(); }
	p.advance(); NodeId value = NONE;
	if (p.match(EQ)) value = parse_expr(p);
	if (!p.expect(EOS, "expected ';' after constant declaration")) return p.sync_stmt();
	return p.finish(VAR_DECL, name, first, ty, value);
}

fn NodeId parse_return_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	NodeId value = NONE;
	if (!p.at(EOS)) value = parse_expr(p);
	if (!p.expect(EOS, "expected ';'")) return p.sync_stmt();
	return p.finish(RETURN, kw, first, value);
}

fn NodeId parse_label(Parser* p) @local
{
	uint first = p.pos; uint name = p.advance(); p.advance();
	NodeId target = parse_stmt(p);
	return p.finish(LABEL, name, first, target);
}

<* The name token of a `LABEL:` before a loop, `if` or `switch`, or NO_TOKEN. *>
fn uint parse_optional_label(Parser* p) @local
{
	if (p.at(CONST_IDENT) && p.peek_type(1) == COLON)
	{
		uint name = p.advance(); p.advance();
		return name;
	}
	return NO_TOKEN;
}

fn NodeId parse_condition(Parser* p) @local
{
	p.expect(LPAREN, "expected '('");
	NodeId cond = parse_condition_list(p);
	p.expect(RPAREN, "expected ')' after condition");
	return cond;
}

fn NodeId parse_condition_list(Parser* p) @local
{
	uint first = p.pos;
	NodeId cond = parse_condition_item(p);
	while (p.at(COMMA))
	{
		uint comma = p.advance();
		NodeId right = parse_condition_item(p);
		cond = p.finish(BINARY, comma, first, cond, right);
	}
	return cond;
}

fn NodeId parse_condition_item(Parser* p) @local
{
	uint start = p.pos;
	NodeId mark = (NodeId)p.ast.len();
	NodeId item = dispatch_condition_item(p);
	return p.adopt(item, ERROR_STMT, mark, start);
}

fn NodeId dispatch_condition_item(Parser* p) @local
{
	uint first = p.pos;
	if (p.at(TRY) || p.at(CATCH)) return parse_unwrap_condition(p);
	if (p.at(VAR))
	{
		p.advance(); uint name = p.pos;
		if (!p.at(IDENT) && !p.at(CT_IDENT))
		{
			p.error("expected a variable name in condition");
			return p.sync_stmt();
		}
		p.advance(); p.expect(EQ, "expected '=' in variable condition");
		NodeId value = parse_expr(p);
		return p.finish(VAR_DECL, name, first, NONE, value);
	}
	if (looks_like_local_decl(p) || looks_like_ct_condition_decl(p))
	{
		NodeId ty = parse_type(p); uint name = p.pos;
		if (!p.at(IDENT) && !p.at(CT_IDENT))
		{
			p.error("expected a local name after condition type");
			return p.sync_stmt();
		}
		p.advance(); skip_stmt_attributes(p); NodeId value = NONE;
		if (p.match(EQ)) value = parse_expr(p);
		return p.finish(VAR_DECL, name, first, ty, value);
	}
	return parse_expr(p);
}

<*
 `try`/`catch` in a condition: one unwrap, then for `try` the chain
 `('&&' (try_unwrap | expr))*`. The compiler parses each part of the chain
 above the precedence of `&&`.
*>
fn NodeId parse_unwrap_condition(Parser* p) @local
{
	uint first = p.pos;
	bool is_try = p.at(TRY);
	NodeId chain = parse_unwrap(p);
	while (is_try && p.at(AND))
	{
		uint and_tok = p.advance();
		NodeId right = p.at(TRY) ? parse_unwrap(p) : parse_expr(p, Prec.RELATIONAL);
		chain = p.finish(BINARY, and_tok, first, chain, right);
	}
	// Whatever other operator follows applies to all of it.
	return parse_expr_rest(p, chain, first, Prec.LOWEST);
}

<*
 One `try`/`catch`. With a binding (`try x = e`, `try T x = e`) the
 TRY_EXPR/CATCH_EXPR wraps a VAR_DECL, the way the expression form wraps an
 ASSIGN: the keyword comes before the declared type in the source, so the
 unwrap cannot be the VAR_DECL's initializer.
*>
fn NodeId parse_unwrap(Parser* p) @local
{
	uint first = p.pos;
	bool is_try = p.at(TRY);
	NodeKind kind = is_try ? NodeKind.TRY_EXPR : NodeKind.CATCH_EXPR;
	uint kw = p.advance();
	uint operand_first = p.pos;
	NodeId type = NONE;
	if (!(p.at(IDENT) && p.peek_type(1) == EQ))
	{
		// `$Type x = e`: a `$Type` may stand for the whole type. Where no
		// binding follows, it starts the operand like any other type.
		if (!looks_like_local_decl(p) && !p.at(CT_TYPE_IDENT))
		{
			NodeId operand = parse_expr(p, Prec.RELATIONAL);
			return p.finish(kind, kw, first, operand);
		}
		type = parse_type(p);
		if (!((p.at(IDENT) || p.at(CT_IDENT)) && p.peek_type(1) == EQ))
		{
			// Not a binding after all: the type starts the operand.
			NodeId operand = parse_expr_after_type(p, type, operand_first, Prec.RELATIONAL);
			return p.finish(kind, kw, first, operand);
		}
	}
	uint name = p.advance(); p.advance();
	// A `try` value stops before '&&', which continues the chain.
	NodeId value = parse_expr(p, is_try ? Prec.RELATIONAL : Prec.LOWEST);
	NodeId binding = p.finish(VAR_DECL, name, operand_first, type, value);
	return p.finish(kind, kw, first, binding);
}

fn bool looks_like_ct_condition_decl(Parser* p) @local
{
	if (!p.at(CT_TYPE_IDENT)) return false;
	TokenType suffix = p.peek_type(1);
	if (suffix == IDENT || suffix == CT_IDENT) return true;
	if (suffix == STAR || suffix == QUESTION)
	{
		return p.peek_type(2) == IDENT || p.peek_type(2) == CT_IDENT;
	}
	return false;
}

fn NodeId parse_if_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	uint label = parse_optional_label(p);
	NodeId cond = parse_condition(p);
	NodeId yes = parse_stmt(p); NodeId no = NONE;
	if (p.match(ELSE)) { no = parse_stmt(p); }
	NodeId[3] kids = { cond, yes, no };
	NodeId[<2>] range = p.ast.add_children(&kids);
	NodeId n = p.finish(IF, kw, first, range[0], range[1]);
	return wrap_optional_label(p, label, n, first);
}

fn NodeId wrap_optional_label(Parser* p, uint label, NodeId target, uint first) @local
{
	if (label == NO_TOKEN) return target;
	return p.finish(LABEL, label, first, target);
}

fn NodeId parse_while_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint label = parse_optional_label(p);
	NodeId cond = parse_condition(p); NodeId body = parse_stmt(p);
	NodeId n = p.finish(WHILE, kw, first, cond, body);
	return wrap_optional_label(p, label, n, first);
}

fn NodeId parse_do_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint label = parse_optional_label(p);
	NodeId body = parse_block(p); NodeId cond = NONE;
	if (p.match(WHILE)) { cond = parse_condition(p); p.expect(EOS, "expected ';' after do-while"); }
	else { p.expect(EOS, "expected ';' after do block"); }
	NodeId n = p.finish(DO, kw, first, body, cond);
	return wrap_optional_label(p, label, n, first);
}

fn NodeId parse_for_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint label = parse_optional_label(p);
	List{NodeId} kids; kids.tinit(); p.expect(LPAREN, "expected '(' after for");
	if (p.at(EOS)) { p.advance(); kids.push(NONE); }
	// `for (sz j = 10; ...)`: a declaration-shaped init clause. parse_decl_stmt
	// consumes its own trailing ';', matching exactly the separator the
	// for-loop header needs here. Missing this case does not just mis-parse
	// one node -- parse_expr chokes on the bare type keyword and desyncs
	// the whole clause sequence, which is what test/parser/conformance.c3
	// caught on lib/std/sort/binarysearch.c3.
	else
	{
		kids.push(parse_clauses(p, &parse_for_init_item));
		p.expect(EOS, "expected ';' after for initializer");
	}
	if (p.at(EOS)) { p.advance(); kids.push(NONE); }
	else { kids.push(parse_condition_list(p)); p.expect(EOS, "expected ';' after for condition"); }
	kids.push(p.at(RPAREN) ? NONE : parse_clauses(p, &parse_clause_expr));
	p.expect(RPAREN, "expected ')' after for clauses"); kids.push(parse_stmt(p));
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	NodeId n = p.finish(FOR, kw, first, range[0], range[1]);
	return wrap_optional_label(p, label, n, first);
}

<* One `decl_or_expr` item in a for initializer; its comma and semicolon
   separators belong to parse_for_stmt, so repeated typed declarations work. *>
fn NodeId parse_for_init_item(Parser* p) @local
{
	uint first = p.pos;
	NodeId mark = (NodeId)p.ast.len();
	if (p.match(VAR))
	{
		uint name = p.pos;
		if (!p.at(IDENT) && !p.at(CT_IDENT))
		{
			p.error("expected a variable name in for initializer");
			return p.adopt(NONE, ERROR_STMT, mark, first);
		}
		p.advance(); p.expect(EQ, "expected '=' in for variable declaration");
		NodeId value = parse_expr(p);
		return p.finish(VAR_DECL, name, first, NONE, value);
	}
	if (looks_like_local_decl(p) || (p.at(CT_TYPE_IDENT) && p.peek_type(1) != EQ))
	{
		NodeId ty = parse_type(p); uint name = p.pos;
		if (!p.at(IDENT) && !p.at(CT_IDENT))
		{
			p.error("expected a local name in for initializer");
			return p.adopt(NONE, ERROR_STMT, mark, first);
		}
		p.advance(); skip_stmt_attributes(p); NodeId value = NONE;
		if (p.match(EQ)) value = parse_expr(p);
		return p.finish(VAR_DECL, name, first, ty, value);
	}
	return parse_expr(p);
}

<* True when a `foreach` variable is typed; an untyped one is a plain IDENT. *>
fn bool starts_foreach_type(Parser* p) @local
{
	TokenType t = p.peek_type();
	if (is_local_decl_start(t) || t == CT_TYPE_IDENT || t == CT_TYPEOF || t == CT_TYPEFROM) return true;
	return qualified_path_end(p, 0) != 0;
}

fn NodeId parse_foreach_stmt(Parser* p, bool reverse) @local
{
	uint first = p.pos; uint kw = p.advance(); uint label = parse_optional_label(p);
	List{NodeId} vars; vars.tinit(); p.expect(LPAREN, "expected '(' after foreach");
	do
	{
		NodeId ty = NONE;
		if (starts_foreach_type(p)) ty = parse_type(p);
		p.match(AMP);
		uint name = p.pos;
		if (!p.at(IDENT)) { p.error("expected foreach variable"); return p.sync_stmt(); }
		p.advance(); vars.push(p.finish(IDENT, name, name, ty));
	} while (p.match(COMMA));
	p.expect(COLON, "expected ':' before collection");
	NodeId collection = parse_expr(p); p.expect(RPAREN, "expected ')' after foreach");
	NodeId body = parse_stmt(p); List{NodeId} kids; kids.tinit();
	kids.push(collection); kids.push(body); foreach (v : vars.to_tarray()) kids.push(v);
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	NodeId n = p.finish(reverse ? FOREACH_R : FOREACH, kw, first, range[0], range[1]);
	return wrap_optional_label(p, label, n, first);
}

fn NodeId parse_switch_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint label = parse_optional_label(p);
	NodeId subject = NONE;
	if (p.at(LPAREN)) subject = parse_condition(p);
	if (subject) skip_stmt_attributes(p);
	p.expect(LBRACE, "expected '{' after switch"); List{NodeId} kids; kids.tinit(); kids.push(subject);
	while (!p.at_end() && !p.at(RBRACE))
	{
		collect_stmt(p, &kids);
	}
	p.expect(RBRACE, "expected '}' after switch");
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	NodeId n = p.finish(SWITCH, kw, first, range[0], range[1]);
	return wrap_optional_label(p, label, n, first);
}

fn void skip_stmt_attributes(Parser* p) @local
{
	uint first = p.pos;
	while (p.at(AT_IDENT) || p.at(AT_TYPE_IDENT) || p.at(AT_CONST_IDENT))
	{
		p.advance();
		if (!p.match(LPAREN)) continue;
		int depth = 1;
		while (!p.at_end() && depth > 0)
		{
			if (p.at(LPAREN)) depth++;
			if (p.at(RPAREN)) depth--;
			p.advance();
		}
	}
	p.require_balanced(first);
}

fn NodeId parse_case_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	uint label_first = p.pos;
	NodeId label = parse_case_range(p, label_first, parse_expr(p));
	uint colon = expect_delimiter(p, "expected ':' after case");
	List{NodeId} body; body.tinit();
	while (!p.at_end() && !p.at(RBRACE) && !p.at(CASE) && !p.at(DEFAULT))
	{
		collect_stmt(p, &body);
	}
	NodeId body_node = make_block(p, body, colon);
	return p.finish(CASE, kw, first, label, body_node);
}

<* A `case` label that began at `first` with `value`: that, or a `value..high` RANGE. *>
fn NodeId parse_case_range(Parser* p, uint first, NodeId value) @local
{
	if (!p.at(DOTDOT)) return value;
	uint dots = p.advance();
	NodeId high = parse_expr(p);
	return p.finish(RANGE, dots, first, value, high);
}

<* One clause of a comma list, as parsed by `parse_clauses`. *>
alias ClauseFn = fn NodeId(Parser* p);

<*
 `clause (',' clause)*` for a `for` or `$for` header slot: one node, so
 several clauses form a left-deep BINARY chain whose `tok` is the comma.
*>
fn NodeId parse_clauses(Parser* p, ClauseFn clause) @local
{
	uint first = p.pos;
	NodeId list = clause(p);
	while (p.at(COMMA))
	{
		uint comma = p.advance();
		NodeId right = clause(p);
		list = p.finish(BINARY, comma, first, list, right);
	}
	return list;
}

fn NodeId parse_clause_expr(Parser* p) @local => parse_expr(p);

fn NodeId parse_default_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint colon = expect_delimiter(p, "expected ':' after default");
	List{NodeId} body; body.tinit();
	while (!p.at_end() && !p.at(RBRACE) && !p.at(CASE) && !p.at(DEFAULT))
	{
		collect_stmt(p, &body);
	}
	NodeId body_node = make_block(p, body, colon);
	return p.finish(DEFAULT, kw, first, body_node);
}

fn NodeId parse_nextcase_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); NodeId label = NONE; NodeId value = NONE;
	if (p.at(CONST_IDENT) && p.peek_type(1) == COLON)
	{ uint tok = p.advance(); label = p.finish(IDENT, tok, tok); p.advance(); }
	if (!p.at(EOS) && !p.at(DEFAULT)) { value = parse_expr(p); }
	else if (p.match(DEFAULT)) { value = p.finish(DEFAULT, p.pos - 1, p.pos - 1); }
	p.expect(EOS, "expected ';' after nextcase"); NodeId[2] kids = { label, value };
	NodeId[<2>] range = p.ast.add_children(&kids);
	return p.finish(NEXTCASE, kw, first, range[0], range[1]);
}

fn NodeId parse_jump_stmt(Parser* p, NodeKind kind) @local
{
	uint first = p.pos; uint kw = p.advance(); NodeId label = NONE;
	if (p.at(CONST_IDENT)) { uint t = p.advance(); label = p.finish(IDENT, t, t); }
	if (!p.expect(EOS, "expected ';' after jump")) return p.sync_stmt();
	return p.finish(kind, kw, first, label);
}

fn NodeId parse_defer_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	if (p.match(TRY) || p.match(CATCH)) {}
	else if (p.at(LPAREN) && p.peek_type(1) == CATCH)
	{
		p.advance(); p.advance();
		if (!p.at(IDENT)) { p.error("expected catch variable"); }
		else { p.advance(); }
		p.expect(RPAREN, "expected ')'");
	}
	NodeId body = parse_stmt(p); return p.finish(DEFER, kw, first, body);
}

fn NodeId parse_assert_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); List{NodeId} kids; kids.tinit();
	p.expect(LPAREN, "expected '(' after assert");
	if (!p.at(RPAREN)) do { kids.push(parse_expr(p)); } while (p.match(COMMA));
	p.expect(RPAREN, "expected ')' after assert"); p.expect(EOS, "expected ';' after assert");
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	return p.finish(ASSERT, kw, first, range[0], range[1]);
}

fn NodeId parse_asm_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); uint open = p.pos;
	if (p.match(LPAREN))
	{
		int d = 1; while (!p.at_end() && d > 0) { if (p.at(LPAREN)) d++; if (p.at(RPAREN)) d--; p.advance(); }
		skip_stmt_attributes(p);
		p.expect(EOS, "expected ';' after asm");
	}
	else
	{
		skip_stmt_attributes(p);
		if (!p.expect(LBRACE, "expected '{' after asm")) return p.sync_stmt();
		int d = 1;
		while (!p.at_end() && d > 0) { if (p.at(LBRACE)) d++; if (p.at(RBRACE)) d--; p.advance(); }
	}
	p.require_balanced(first);
	List{NodeId} no_kids; no_kids.tinit();
	NodeId[<2>] range = p.ast.add_children(no_kids.to_tarray());
	return p.finish(ASM_BLOCK, kw, first, range[0], range[1]);
}

<*
 `yes`/`no` collect the branch bodies. Every statement-collecting loop here
 guards forward progress the same way `parse_block` does: a construct that
 desyncs the token stream (see `parse_for_stmt`'s declaration-init fix,
 which this guard would otherwise have let spin forever on) must still
 terminate, even if the resulting tree is wrong. The conformance/resilience
 gate (src/test/conformance.c3) is what caught this.
*>
fn NodeId parse_ct_if_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); NodeId cond = parse_expr(p); uint colon = expect_delimiter(p, "expected ':' after $if");
	List{NodeId} yes; yes.tinit(); List{NodeId} no; no.tinit(); bool in_else = false;
	while (!p.at_end() && !p.at(CT_ENDIF))
	{
		if (p.match(CT_ELSE)) { in_else = true; continue; }
		collect_stmt(p, in_else ? &no : &yes);
	}
	p.expect(CT_ENDIF, "expected $endif");
	NodeId[3] kids = { cond, make_block(p, yes, colon), no.len() ? make_block(p, no, NO_TOKEN) : NONE };
	NodeId[<2>] range = p.ast.add_children(&kids); return p.finish(CT_IF, kw, first, range[0], range[1]);
}

<*
 The brace-less BLOCK around the statements of a `case` or compile-time
 branch. An empty one spans `delimiter`, the `:` that opens the branch; it is
 NONE where that is missing, as there is no token it could cover.
*>
fn NodeId make_block(Parser* p, List{NodeId} kids, uint delimiter) @local
{
	NodeId[] items = kids.to_tarray();
	if (!items.len)
	{
		if (delimiter == NO_TOKEN) return NONE;
		return p.ast.add(BLOCK, delimiter, delimiter, delimiter);
	}
	NodeId[<2>] range = p.ast.add_children(items);
	uint first = p.ast.node(items[0]).first_tok;
	uint last = p.ast.node(items[items.len - 1]).last_tok;
	return p.ast.add(BLOCK, first, first, last, range[0], range[1]);
}

<* Consume the ':' that opens a branch and return its token, or NO_TOKEN. *>
fn uint expect_delimiter(Parser* p, String what) @local
{
	uint at = p.pos;
	return p.expect(COLON, what) ? at : NO_TOKEN;
}

fn NodeId parse_ct_switch_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	NodeId subject = NONE;
	// The expression grammar reads a bare type as well as `int[]::size`.
	if (!p.at(COLON)) subject = parse_expr(p);
	p.expect(COLON, "expected ':' after $switch subject");
	List{NodeId} kids; kids.tinit(); kids.push(subject);
	// A '}' of this level belongs to an enclosing block: like an arm's body, the
	// switch ends there.
	while (!p.at_end() && !p.at(CT_ENDSWITCH) && !p.at(RBRACE))
	{
		if (p.at(CT_CASE) || p.at(CT_DEFAULT))
		{
			uint f = p.pos; bool is_case = p.at(CT_CASE); uint t = p.advance(); NodeId value = NONE;
			if (is_case)
			{
				uint value_first = p.pos;
				value = parse_case_range(p, value_first, parse_expr(p));
			}
			uint colon = expect_delimiter(p, "expected ':' after compile-time switch arm");
			List{NodeId} body; body.tinit();
			while (!p.at_end() && !p.at(CT_CASE) && !p.at(CT_DEFAULT) && !p.at(CT_ENDSWITCH) && !p.at(RBRACE))
			{
				collect_stmt(p, &body);
			}
			NodeId block = make_block(p, body, colon);
			kids.push(is_case ? p.finish(CASE, t, f, value, block) : p.finish(DEFAULT, t, f, block));
		}
		else
		{
			p.error("expected $case or $default in $switch");
			uint start = p.pos;
			NodeId mark = (NodeId)p.ast.len();
			kids.push(p.adopt(p.sync_stmt(), ERROR_STMT, mark, start));
		}
	}
	p.expect(CT_ENDSWITCH, "expected $endswitch"); NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	return p.finish(CT_SWITCH, kw, first, range[0], range[1]);
}

fn NodeId parse_ct_for_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	NodeId init = NONE; NodeId cond = NONE; NodeId inc = NONE;
	if (!p.at(EOS)) init = parse_clauses(p, &parse_ct_for_clause);
	p.expect(EOS, "expected ';' after $for initializer");
	if (!p.at(EOS)) cond = parse_condition_list(p);
	p.expect(EOS, "expected ';' after $for condition");
	if (!p.at(COLON)) inc = parse_clauses(p, &parse_clause_expr);
	uint colon = expect_delimiter(p, "expected ':' after $for clauses"); List{NodeId} body; body.tinit();
	while (!p.at_end() && !p.at(CT_ENDFOR))
	{
		collect_stmt(p, &body);
	}
	p.expect(CT_ENDFOR, "expected $endfor");
	NodeId block = make_block(p, body, colon); NodeId[4] kids = { init, cond, inc, block };
	NodeId[<2>] range = p.ast.add_children(&kids);
	return p.finish(CT_FOR, kw, first, range[0], range[1]);
}

fn NodeId parse_ct_for_clause(Parser* p) @local
{
	uint first = p.pos;
	NodeId mark = (NodeId)p.ast.len();
	if (p.at(VAR))
	{
		p.advance(); uint name = p.pos;
		if (!p.at(CT_IDENT) && !p.at(CT_TYPE_IDENT)) { p.error("expected compile-time variable name"); return p.adopt(NONE, ERROR_STMT, mark, first); }
		bool is_type = p.at(CT_TYPE_IDENT); p.advance(); NodeId init = NONE;
		if (p.match(EQ)) init = is_type ? parse_type(p) : parse_expr(p);
		return p.finish(VAR_DECL, name, first, NONE, init);
	}
	if (is_local_decl_start(p.peek_type()))
	{
		NodeId ty = parse_type(p); uint name = p.pos;
		if (!p.at(CT_IDENT) && !p.at(IDENT)) { p.error("expected loop variable name"); return p.adopt(NONE, ERROR_STMT, mark, first); }
		p.advance(); NodeId init = NONE;
		if (p.match(EQ)) init = parse_expr(p);
		return p.finish(VAR_DECL, name, first, ty, init);
	}
	return parse_expr(p);
}

fn NodeId parse_ct_foreach_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance();
	List{NodeId} vars; vars.tinit();
	if (p.at(CT_IDENT)) { uint v = p.advance(); vars.push(p.finish(IDENT, v, v)); }
	if (p.match(COMMA) && p.at(CT_IDENT)) { uint v = p.advance(); vars.push(p.finish(IDENT, v, v)); }
	p.expect(COLON, "expected ':' after $foreach variables");
	NodeId collection = parse_expr(p); uint colon = expect_delimiter(p, "expected ':' after $foreach collection");
	List{NodeId} body; body.tinit();
	while (!p.at_end() && !p.at(CT_ENDFOREACH))
	{
		collect_stmt(p, &body);
	}
	p.expect(CT_ENDFOREACH, "expected $endforeach"); NodeId block = make_block(p, body, colon);
	List{NodeId} kids; kids.tinit(); kids.push(collection); kids.push(block);
	foreach (v : vars.to_tarray()) kids.push(v);
	NodeId[<2>] range = p.ast.add_children(kids.to_tarray());
	return p.finish(CT_FOREACH, kw, first, range[0], range[1]);
}

fn NodeId parse_ct_line_stmt(Parser* p, TokenType marker) @local
{
	uint first = p.pos; uint kw = p.advance();
	while (!p.at_end() && !p.at(EOS)) p.advance(); p.expect(EOS, "expected ';' after compile-time statement");
	p.require_balanced(first);
	return p.finish(marker == CT_ECHO ? CT_ECHO_DECL : marker == CT_ASSERT ? CT_ASSERT_DECL : marker == CT_ERROR ? CT_ERROR_DECL : CT_EXPAND, kw, first);
}

fn NodeId parse_ct_type_stmt(Parser* p) @local
{
	uint first = p.pos; uint kw = p.advance(); p.expect(EQ, "expected '=' after compile-time type");
	NodeId value = parse_expr(p); p.expect(EOS, "expected ';' after compile-time type");
	NodeId[] kids = { value };
	NodeId[<2>] range = p.ast.add_children(kids);
	return p.finish(CT_EXPAND, kw, first, range[0], range[1]);
}

fn NodeId parse_expr_stmt(Parser* p) @local
{
	uint first = p.pos;
	bool saved = p.no_init_list; p.no_init_list = true;
	NodeId e = parse_expr(p); p.no_init_list = saved;
	if (e == NONE || p.ast.kind(e) == ERROR_EXPR) return p.sync_stmt();
	if (!p.expect(EOS, "expected ';'")) return p.sync_stmt();
	return p.finish(EXPR_STMT, first, first, e);
}
