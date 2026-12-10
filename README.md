# C3 Parser

A standalone parser for the [C3 programming language](https://c3-lang.org/).
It turns C3 source into a concrete, inspectable AST, built specifically for
tools that read code rather than compile it: linters, formatters, refactoring
tools. Implemented in pure C3, depending only on
[lexer.c3l](https://github.com/konimarti/lexer.c3l).

## Features

- **Resilient on purpose.** Parsing never fails and always returns. Malformed
  or half-typed input comes back as a tree with
  `ERROR_DECL`/`ERROR_STMT`/`ERROR_EXPR` nodes at valid positions, so a caller
  can still analyse whatever did parse: a tool built on this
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
  one subtree without affecting the rest of the walk. It does not recurse, so a
  very deep tree (a long operator chain) cannot overflow the stack.

- **Compile-time declarations are nodes.** A top-level `$exec(...)` is a
  `CT_EXEC` node holding its arguments.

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
