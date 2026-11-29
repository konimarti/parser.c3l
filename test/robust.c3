<*
 Termination on arbitrary input: many truncated and randomly edited sources.

 The budget is structural, not a clock: the parser counts its steps and gives
 up with `parser::GAVE_UP` when they exceed a bound linear in the token
 count, so reaching that bound means some production re-parses or does not
 advance. A loop that neither advances nor takes a step would hang the run.
*>
module c3::parser::robust;

import c3::parser;
import c3::parser::invariants;
import std::collections::list;
import std::io;
import std::os::env;

const String[*] SEEDS = {
	"module t; fn void main() { $switch int[]::size: $case 4: int x; $default: $endswitch }",
	"fn void f() { $switch x: y } }",
	"fn void f() { $Typeof(x)[2]* y = $typefrom(z) w; }",
	"module t; fn void main() { int a = 1; a = (a + 2) * 3; (a).b[0](c)++; }",
	"module t; fn void main() { int a, b; static int c, d; for (int i = 0, int j; i < 2; i++, a++) {} switch (b) { case 1..3: break; default: nextcase; } }",
	"module t; struct Sx { int x, y; union { int z; } } fn int? g() => 1; fn void main() { if (try int v = g() && try w = g()) {} if (catch e = g()) {} }",
	"module t; fn void main() x { main(); } { main(); }",
	"module t; fn int[<4>] @simd f() => {}; fn void main() { Sx s = { .$eval(\"bar\") = 1, [0..1] = 2 }; asm(\"nop\") @align; g($eval(\"arg\"): 1); }",
	"module t; fn void main() { $for var $i = 0, var $j = 9; $i < 2; $i++, $j++: $endfor foreach (t::Foo f, &g : (Foo[1]){ (Foo)1 }) {} }",
	"module t; fn void main() { $if $defined(int x = 1, y): a(); $else b(); $endif $foreach $x, $y : z: $endforeach }",
	"module t; macro @m(x; @body(int y)) @inline { @body(x); } enum E : int (String s) { A { \"a\" } } bitstruct B : int { int a : 0..3; }",
	"module t; interface I : J { fn void f(); } alias F = fn int(int a, ...); typedef T = List{int} @align(4); const int N @private = 1; faultdef A, B;",
	"module t; fn void main() { LABEL: while (var x = f()) { break LABEL; } do { defer (catch err) g(err); } while (a ? b : c); @pool() { return fn int(x) => x ?? 1; }; }",
};

<* Fragments that open constructs and rarely close them. *>
const String[*] NOISE = {
	"(", ")", "{", "}", "[", "]", "[<", ">]", ";", ":", "::", ",", "=", "..", "...", ".", "=>", "&&",
	"$switch", "$case", "$default", "$endswitch", "$if", "$else", "$endif", "$for", "$endfor",
	"$foreach", "$endforeach", "$Typeof(", "$typefrom(", "$defined(", "$eval", "case", "default",
	"try", "catch", "var", "static", "fn", "struct", "enum", "if", "for", "foreach", "switch",
	"asm", "@x", "Foo", "foo::", "int", "x", "1", "\"s\"", "?", "!", "*", "&",
};

struct Rng @local
{
	ulong state;
}

fn uint Rng.below(&self, sz n)
{
	self.state = self.state * 6364136223846793005UL + 1442695040888963407UL;
	return (uint)((self.state >> 33) % (ulong)n);
}

<* `src` truncated, or with one range of its tokens dropped, doubled, moved or replaced by noise. *>
fn String mutate(Rng* rng, String src, String[] words) @local
{
	List{String} out;
	out.tinit();
	sz at = (sz)rng.below(words.len);
	sz len = 1 + (sz)rng.below(6);
	if (at + len > words.len) len = words.len - at;
	switch (rng.below(6))
	{
		case 0:
			return src[:rng.below(src.len)];
		case 1:
			foreach (i, w : words) if (i < at || i >= at + len) out.push(w);
		case 2:
			foreach (i, w : words)
			{
				out.push(w);
				if (i == at + len - 1) foreach (again : words[at:len]) out.push(again);
			}
		case 3:
			sz other = (sz)rng.below(words.len);
			foreach (i, w : words) out.push(i == at ? words[other] : i == other ? words[at] : w);
		default:
			foreach (i, w : words)
			{
				if (i == at) for (sz n = 0; n < len; n++) out.push(NOISE[rng.below(NOISE.len)]);
				out.push(w);
			}
	}
	return string::tjoin(out.array_view(), " ");
}

<* The text of every token of `src`, trivia included except line ends. *>
fn String[] words_of(String src) @local
{
	ParseResult r = parser::parse(tmem, src);
	List{String} out;
	out.tinit();
	foreach (tok : r.toks.all)
	{
		if (tok.type == EOL || tok.type == LINE_COMMENT) continue;
		out.push(tok.text);
	}
	return out.to_tarray();
}

<* Parse `src` and require a tree within the step budget. *>
fn void require_sound(String src) @local
{
	@pool()
	{
		ParseResult r = parser::parse(tmem, src);
		foreach (e : r.errors) assert(e.msg != parser::GAVE_UP, "step budget exhausted on: %s", src);
		Report rep = invariants::check(&r);
		assert(rep.shape_ok(), "%s\n  in: %s", rep.detail, src);
	};
}

fn void hammer(String src, Rng* rng, int rounds) @local
{
	@pool()
	{
		String[] words = words_of(src);
		if (!words.len) return;
		require_sound(src);
		for (int i = 0; i < rounds; i++)
		{
			@pool()
			{
				String once = mutate(rng, src, words);
				require_sound(once);
				// Two edits reach states that one cannot.
				String[] again = words_of(once);
				if (again.len) require_sound(mutate(rng, once, again));
			};
		}
	};
}

fn void edited_seeds_terminate() @test
{
	Rng rng = { 0x5eed };
	foreach (seed : SEEDS)
	{
		for (sz cut = 0; cut <= seed.len; cut++) require_sound(seed[:cut]);
		hammer(seed, &rng, 400);
	}
}

<* Every few files of the test suite, truncated and edited. *>
fn void edited_corpus_files_terminate() @test
{
	String base = env::tget_var("C3C_CHECKOUT") ?? "../c3c";
	String[] files = conformance::find_c3_files(string::tformat("%s/test/unit", base));
	if (!files.len)
	{
		io::printfn("C3C_CHECKOUT '%s' not found; skipping the edited corpus", base);
		return;
	}
	Rng rng = { 0xc0ffee };
	for (sz i = 0; i < files.len; i += 7)
	{
		@pool()
		{
			char[]? bytes = file::load(tmem, files[i]);
			if (try bytes && bytes.len < 20_000) hammer((String)bytes, &rng, 12);
		};
	}
}

<* Nested constructs that a parser which backtracks parses exponentially often. *>
fn void deeply_nested_openers_terminate() @test
{
	String[*] units = {
		"(", "{", "[", "(int)", "(int[", "(Foo{", "(a::B[", "$Typeof(", "$defined(Foo{", "a(", "if (try x = ", "$switch ",
		"$if ", "case 1: ", "fn int() => ", "- ", "a ? ", "List{", "@x(", "struct { ", "int[<", "defer ",
	};
	foreach (unit : units)
	{
		@pool()
		{
			DString s;
			s.tinit();
			s.append("fn void f() { x = ");
			for (int i = 0; i < 400; i++) s.append(unit);
			require_sound(s.str_view());
			for (int i = 0; i < 400; i++) s.append("1]>})+1");
			require_sound(s.str_view());
		};
	}
}
