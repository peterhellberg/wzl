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

wzl reads `zig fmt` output and compares each statement with the previous
statement in the same block, judging a multi-line statement by its first line.
A line only starts a new statement after a line ending in `;`, `{`, `}` or
`,`; everything else is a continuation, including the lines `zig fmt` keeps at
the statement's own indent (the `{` after a multi-line condition, `else` in a
multi-line `if` expression, `;` or `++` after a multi-line string, and `asm`
operands). Comments and string contents are ignored, and a required blank line
goes above any comment attached to the statement. Call arguments, container
fields and switch prongs are list items, not statements, and are left alone. A
blank line is never required at the start of a block.

> [!NOTE]
> wzl only inserts blank lines where `zig fmt` keeps them: after `wzl -w`,
> `zig fmt --check` passes and a second `wzl` run is clean. This is checked
> against the Zig standard library.

A blank line is required:

1. **After `defer`** (`after_defer`): after a single-line `defer` or
   `errdefer`.
2. **After blocks** (`after_block`): after a statement that ends with a bare
   `}`, such as an `if`, `for`, `while` or `switch` block, or a function.
3. **After one-line control** (`after_inline_control`): after a one-line
   `if`, `for` or `while`, such as `if (x) return;` or `for (xs) |x| use(x);`.
4. **After a switch expression** (`after_switch`): after the `};` closing a
   `switch` expression, unless a declaration follows.
5. **Before `return`** (`before_return`): before `return`, `break` and
   `continue`, unless they are the first statement in their block.
6. **Before control** (`before_control`): before `if`, `for`, `while` and
   `switch`, unless the statement above is a single declaration or assignment
   whose name the control statement uses, and which has no `try` or `return`.
7. **Between kinds** (`after_decl`, `after_assign`, `after_expr`): between a
   declaration (`const`/`var`), an assignment (`=`, `+=`, `|=`, `*%=`, ...)
   and an expression statement (calls, `try ...`, `@memcpy(...)`). Statements
   of the same kind may be cuddled.

For example:

```zig
// violation
var buf: [4]u8 = undefined;
@memcpy(buf[0..2], data);
buf[2] = 0x90;
reply(buf[0..3]);

// fixed
var buf: [4]u8 = undefined;

@memcpy(buf[0..2], data);

buf[2] = 0x90;

reply(buf[0..3]);
```

Allowed:

```zig
const rest = parse(input);
if (rest.len == 0) return;
```

## Output and exit status

Diagnostics go to stderr as `path:line: rule: source line`, where `rule` is one
of the names in parentheses above.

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
