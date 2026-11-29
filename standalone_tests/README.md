# Standalone Decoupled Test Suites

All unit, integration, FFI equivalence, and packaging tests are decoupled from the main `hiddify-app` build, `rust/Cargo.toml` workspace, and main `pubspec.yaml` / `analysis_options.yaml`.

## Directory Layout
- `standalone_tests/rust/` — Independent Cargo package (`hiddify-standalone-tests`) containing all Rust unit, integration, and C-ABI v10 equivalence tests across all 7 workspace crates.
- `standalone_tests/dart/` — Independent Flutter test package (`hiddify_standalone_tests`) referencing the root `hiddify` package via `path: ../..`, containing all Dart/Flutter unit, widget, drift migration, and Rust FFI equivalence tests plus `test.configs/`.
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
