# setup-mcpp

A GitHub Action that installs [mcpp](https://github.com/mcpp-community/mcpp), the C++23 modules build tool,
on Linux, macOS and Windows runners. mcpp is installed through [xlings](https://github.com/openxlings/xlings)
and placed on `PATH`. On Windows the action's steps run in Git Bash with its path conversion,
whatever the workflow sets for its own steps (`MSYS_NO_PATHCONV`).

```yaml
- uses: mcpp-community/setup-mcpp@v1
- run: mcpp build && mcpp test
```

## Inputs

| Input | Default | Meaning |
|---|---|---|
| `version` | `latest` | mcpp release, such as `2026.11.16.1` |
| `xlings-version` | `latest` | xlings release that installs mcpp |
| `mirror` | `GLOBAL` | package mirror, `GLOBAL` or `CN` |
| `toolchains` | | toolchains to install; each line is one `mcpp toolchain install` argument list |
| `cache` | `false` | keep `~/.xlings` and `~/.mcpp` in the Actions cache |

The cache key names the operating system, the architecture, both releases, the toolchain list and the hash
of `mcpp.lock`.

### A checkout that declares mcpp

A checkout whose xlings project file (`xlings.toml`, or the `.xlings.json` xlings writes it from) names mcpp
has mcpp in the project's environment: in the checkout, `mcpp` is the release the file names, installed in the
project. The action installs that release in the project (`xlings install` in the checkout) and in the home, so
`mcpp` is the same release in the checkout and elsewhere; `version` is then the declared release or `latest`,
and another release is refused. A `.xlings.json` with `"projectScope": false` declares tools without making its
directory a project, and the home install alone is made.

## Outputs

| Output | Meaning |
|---|---|
| `version` | the installed mcpp release |
| `cache-hit` | `true` when the cache was restored by its exact key |

## Example

```yaml
jobs:
  build:
    strategy:
      matrix:
        os: [ubuntu-24.04, ubuntu-24.04-arm, macos-15, windows-2022]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4
      - uses: mcpp-community/setup-mcpp@v1
        with:
          version: 2026.11.16.1
          cache: true
          toolchains: |
            llvm
      - run: mcpp build --release
```

## License

Apache-2.0
