# Contributing

Issues and pull requests are welcome. For a vulnerability, see [SECURITY.md](SECURITY.md) (privately, please).

Design in one line: all logic is in `cdc-scan` (Rust, std only, no dependencies); `shell/cdc.bash` and
`shell/cdc.zsh` stay thin glue held to the same behaviour. [docs/DETAILS.md](docs/DETAILS.md) explains the
architecture, semantics and platforms.

Before a pull request:
- `cd scanner && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test` (rustfmt at 120
  columns, `scanner/rustfmt.toml`; MSRV Rust 1.80).
- `bash tests/test_cdc.sh` (bash and zsh), `bash tests/test_install.sh`, `python3 tests/test_interactive.py`;
  `shellcheck -S warning` on the shell files. With Docker: `bash tests/e2e/run.sh`. The full list:
  [docs/DETAILS.md#verification](docs/DETAILS.md#verification). CI runs all of it.
- A fix comes with a test that fails without it; a new option or variable appears in `cdc -h`, `man/man1/cdc.1`
  and README.md (the suite checks this).
- Keep `install.sh` runnable by bash 3.2 (macOS `/bin/bash`) and the glue by bash ≥ 4.4.
- The glue ↔ engine protocol (`cdc-scan go` prints `<cursor>\t<dir>`; the subcommands the glue calls) changes only
  backwards compatibly: after `cdc -u`, shells that are already open run their old glue against the new engine.
