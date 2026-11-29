# C3 Parser

A standalone parser for the [C3 programming language](https://c3-lang.org/).
It turns C3 source into a concrete, inspectable AST, built specifically for
tools that read code rather than compile it: linters, formatters, refactoring
tools. Implemented in pure C3, depending only on
[lexer.c3l](https://github.com/konimarti/lexer.c3l).

For most production tooling today — syntax highlighting, editor integration,
incremental re-parsing while typing — [tree-sitter-c3](https://github.com/c3lang/tree-sitter-c3)
is the mature, battle-tested choice; it already powers `c3-lsp` and C3 support
in Neovim and Emacs. This library fills a different gap: a
parser in pure C3 for tools that are themselves written in C3.

## Features

- **Resilient on purpose.** Parsing never fails and always returns. Malformed
  or half-typed input comes back as a tree with
  `ERROR_DECL`/`ERROR_STMT`/`ERROR_EXPR` nodes at valid positions, so a caller
  can still analyse whatever did parse — the point, since a tool built on this
  runs on code while it's being edited. `ERROR_DECL` and `ERROR_STMT` keep
  what was parsed inside the broken region as their children, including the
  statements of braced blocks; a function with a broken header keeps its body.
  A construct that is missing altogether is `NONE` and listed in `errors`.

- **A flat arena, not a tree of pointers.** Every node lives in one
  contiguous array; a node's children are a slice into one shared array, not
  individually heap-allocated lists. Cache-friendly, and makes the whole tree
  one `Ast.free()` away from gone. The nodes form a real tree, on any input:
  each is reached from the root once, lies inside its parent's span and does
  not overlap its siblings.

- **One generic visitor.** `parser::walk` depth-first visits every node,
  parents before children; a visitor returns `false` to stop descending into
  one subtree without affecting the rest of the walk.

- **Verified against the real compiler, not a second grammar spec.** The test
  suite parses the real C3 standard library and compiler test suite (a
  sibling `c3c` checkout) and checks for zero unexpected `ERROR_*` nodes on
  valid code, and that the parser never crashes on deliberately invalid code.

## Example

```c3
import c3::parser;

ParseResult r = parser::parse(mem, src);
defer r.free();
// r.ast, r.toks, r.errors -- never fails; malformed input yields ERROR_*
// nodes with valid spans, so it works on code that is being typed.

parser::walk(r.ast, r.ast.root, fn bool(ast, id, ctx) {
	// called once per node, parents before children
	return true; // false skips this node's children
}, null);
```

## AST layout changes

Code written against the earlier layout needs these updates (details in
[`src/ast.c3`](src/ast.c3)):

- `int a, b;` is two `VAR_DECL` statements, `int x, y;` two `MEMBER`s. Only the
  first has a type; later ones have `NONE` there. Statements and members
  include their `;`.
- `try`/`catch` bindings are `TRY_EXPR`/`CATCH_EXPR` around a `VAR_DECL`
  (before: the other way round).
- Comma-separated `for`/`$for` clauses are a comma `BINARY`; `case a..b:` has a
  `RANGE` label.
- `ERROR_DECL`/`ERROR_STMT` are list-bearing: read their children with
  `Ast.children`, not `lhs`/`rhs`.
- Any slot can be `NONE` on broken input.
- `enum`/`constdef`/`constset` underlying types are children of the
  declaration.
- A node built on a parenthesized operand, such as the `*` in `(a + 2) * 3`,
  now starts at the `(`. The operand's own span still excludes its
  parentheses, and they still have no node.
- `$eval(...)` standing for a name in an initializer designator (`.$eval("x") =
  v`) or an argument name (`.$eval("x") = v`, `$eval("x"): v`) is a `CALL`
  node, as it already was in `obj.$eval("x")`.
- `@simd` is part of the `TYPE_VEC` span, no longer a separate `ATTR`.
- Attributes of a `var` declaration no longer leave unattached `ATTR` nodes in
  the arena.

## Testing

```sh
c3l sync    # fetch lexer.c3l
c3c test
```

The conformance/resilience test suite looks for a sibling `c3c` checkout via
the `C3C_CHECKOUT` environment variable (default `../c3c`); without one,
those specific tests report it and skip rather than fail.

## License

MIT License [konimarti](https://github.com/konimarti)
