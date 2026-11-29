//! Standalone CLI replacement for `hiddify-core/cmd/cmd_config_parse.go`.
//!
//! Usage:
//!   hiddify-parse <path> [-o <output-path>] [--full]

use std::env;
use std::fs;
use std::process;

use hiddify_config::offline_parser::{parse_config_offline, ParseOfflineRequest};

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let mut input_path: Option<String> = None;
    let mut output_path: Option<String> = None;
    let mut full_config = false;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-o" | "--output" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("missing value for -o/--output");
                    process::exit(2);
                }
                output_path = Some(args[i].clone());
            }
            "--full" => full_config = true,
            arg if arg.starts_with('-') => {
                eprintln!("unknown flag: {arg}");
                process::exit(2);
            }
            arg => {
                if input_path.is_none() {
                    input_path = Some(arg.to_string());
                } else {
                    eprintln!("unexpected extra argument: {arg}");
                    process::exit(2);
                }
            }
        }
        i += 1;
    }

    let Some(path) = input_path else {
        eprintln!("Usage: hiddify-parse <config-path> [-o <output-path>] [--full]");
        process::exit(2);
    };

    let content = match fs::read_to_string(&path) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("failed to read {path}: {e}");
            process::exit(1);
        }
    };

    let parsed = match parse_config_offline(&ParseOfflineRequest {
        content,
        full_config,
        use_xray_when_possible: false,
    }) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("parse error: {e}");
            process::exit(1);
        }
    };

    let json_bytes = match serde_json::to_string_pretty(&parsed) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("serialize error: {e}");
            process::exit(1);
        }
    };

    if let Some(out) = output_path {
        if let Err(e) = fs::write(&out, format!("{json_bytes}\n")) {
            eprintln!("failed to write {out}: {e}");
            process::exit(1);
        }
        println!("result successfully written to {out}");
    } else {
        println!("{json_bytes}");
    }
}
