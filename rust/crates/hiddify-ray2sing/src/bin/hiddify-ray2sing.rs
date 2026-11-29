//! Standalone CLI replacement for `hiddify-core/ray2sing/cmd`.
//!
//! Usage:
//!   hiddify-ray2sing convert <link-or-base64>
//!   hiddify-ray2sing <link-or-base64>

use std::env;
use std::io::{self, Read};
use std::process;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let input = match args.as_slice() {
        [cmd, link] if cmd == "convert" => link.clone(),
        [flag] if flag == "-" => {
            let mut buf = String::new();
            if let Err(e) = io::stdin().read_to_string(&mut buf) {
                eprintln!("failed to read stdin: {e}");
                process::exit(1);
            }
            buf
        }
        [link] if !link.starts_with('-') => link.clone(),
        _ => {
            eprintln!("Usage: hiddify-ray2sing convert <link>");
            process::exit(2);
        }
    };

    match hiddify_ray2sing::ray2singbox(&input, false) {
        Ok(json) => println!("{json}"),
        Err(e) => {
            eprintln!("error: {e}");
            process::exit(1);
        }
    }
}
