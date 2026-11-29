# wzl 🦦

A tiny whitespace linter for Zig, inspired by Go's
[wsl](https://github.com/bombsimon/wsl). The name means "whitespace Zig linter".

It checks blank-line placement in Zig sources and can optionally fix files in
place.

## Quick start

```sh
zig build --prefix ~/.local   # install to ~/.local/bin/wzl
wzl                           # check src/*.zig
wzl -w                        # fix src/*.zig in place
```

## Install

Requires Zig 0.17.1.

```sh
zig build --prefix ~/.local
```

This installs a stripped binary at `~/.local/bin/wzl`, built with Zig's `.safe`
optimize mode.

## Usage

```sh
wzl                           # scan src/*.zig in the current directory
wzl src/foo.zig src/bar.zig   # check specific files
wzl -w                        # fix src/*.zig in place
wzl --write src/foo.zig       # fix a specific file
```

From a checkout of this repository, without installing:

```sh
zig run src/wzl.zig
```

To lint a different project, install the binary and run `wzl` from that
project's root.

> [!NOTE]
> With no file arguments, wzl scans `src/*.zig` and caps each file at 1 MiB.
> Without `src/`, it prints a hint and exits with status 1.

## Rules

1. **After `defer`** — a single-line `defer` statement must be followed by a
   blank line, unless the block is ending. A `defer { ... }` block is left alone.
2. **After declaration runs** — two or more consecutive `const`/`var`
   declarations need a blank line before an `if`, `for`, or `while`.
3. **After blocks** — a bare `}` needs a blank line before the next sibling
   statement at the same or outer indentation. Declarations and closing braces
   are exempt. Closers like `};`, `},` and `});` are not block ends.
4. **After an early exit** — a statement containing `return` or `try` needs a
   blank line before a following `return`, `if`, `for`, or `while`, unless the
   statement ends a block opener (`while (try ...) {`).
5. **After a declaration** — a `const`/`var` declaration followed by an
   assignment needs a blank line.
6. **After a switch expression** — the `};` closing a `switch` needs a blank
   line before the next non-declaration statement.
7. **After a single-line loop** — a one-line `for`/`while` followed by an
   assignment needs a blank line.

For example:

```zig
// violation
defer free(x);
use(x);

// fixed
defer free(x);

use(x);
```

Deliberately allowed: a single declaration without an early exit cuddled with
the control statement that uses it, `else if` chains, consecutive closing
braces, switch-case arm closings (`},`), and statements inside the enclosing
block after a nested block.

## Output and exit status

Diagnostics go to stderr as `path:line: rule: source line`, where `rule` is one
of `after_defer`, `after_decl_run`, `after_block`, `after_early_exit`,
`after_decl`, `after_switch`, or `after_inline_loop`.

| Mode             | No violations | Violations found |
| ---------------- | ------------- | ---------------- |
| default          | `0`           | `1`              |
| `-w` / `--write` | `0`           | `0` (fixed)      |

With `-w`, each change is printed as `path:line: rule: fixed` and the file is
rewritten in place. Without it, nothing is modified.

> [!WARNING]
> `-w` / `--write` edits files in place with no backup. Use it on version-controlled
> sources so you can review the diff.

## License

MIT, see [LICENSE](LICENSE).
