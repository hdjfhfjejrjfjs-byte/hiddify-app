# Standalone Decoupled Test Suites

All unit, integration, FFI equivalence, and packaging tests are decoupled from the main `hiddify-app` build, `rust/Cargo.toml` workspace, and main `pubspec.yaml` / `analysis_options.yaml`.

## Directory Layout
- `standalone_tests/rust/` — Independent Cargo package (`hiddify-standalone-tests`) containing Rust unit, integration, and C-ABI v11 equivalence tests across all 8 workspace crates (including `hiddify-firewall`).
- `standalone_tests/dart/` — Independent Flutter test package (`hiddify_standalone_tests`) referencing the root `hiddify` package via `path: ../..`, containing Dart/Flutter unit, widget, drift migration, Rust FFI equivalence, and performance benchmark (`test/perf/`) suites.
- `standalone_tests/packaging/` — Independent Python `unittest` suites for Linux AppImage packaging and launcher behavior.

## Running Tests
```bash
# Rust standalone test suite (or `./scripts/build_rust.sh test`)
cargo test --manifest-path standalone_tests/rust/Cargo.toml

# Dart / Flutter standalone test suite
(cd standalone_tests/dart && flutter pub get && flutter test)

# Packaging Python tests
python3 -m unittest discover -s standalone_tests/packaging -v
```
