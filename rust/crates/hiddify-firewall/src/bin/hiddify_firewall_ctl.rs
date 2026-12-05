//! Privileged out-of-process firewall daemon & CLI (`hiddify-firewall-ctl`).
//!
//! Usage:
//!   hiddify-firewall-ctl daemon <handshake_init.json>
//!   hiddify-firewall-ctl apply <policy.json> [status_out.json]
//!   hiddify-firewall-ctl disable <disable_req.json> [status_out.json]
//!   hiddify-firewall-ctl emergency-reset <disable_req.json> [status_out.json]
//!   hiddify-firewall-ctl status <working_dir> [status_out.json]

use std::env;
use std::fs;
use std::path::Path;
use std::process::ExitCode;

use hiddify_firewall::daemon::run_daemon_from_file;
use hiddify_firewall::state::atomic_write_private_file;
use hiddify_firewall::{
    apply_policy, disable, emergency_reset, status, DisableFirewallRequest, FirewallPolicy,
    FirewallStatus,
};

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        eprintln!(
            "Usage: {} <daemon|apply|disable|emergency-reset|status> <input_path_or_dir> [output_json_path]",
            args.first()
                .map(String::as_str)
                .unwrap_or("hiddify-firewall-ctl")
        );
        return ExitCode::from(2);
    }

    let sub = args[1].as_str();
    let input_arg = &args[2];
    let output_path = args.get(3);

    if sub == "daemon" {
        return match run_daemon_from_file(Path::new(input_arg), true) {
            Ok(()) => ExitCode::SUCCESS,
            Err(msg) => {
                eprintln!("{msg}");
                ExitCode::from(1)
            }
        };
    }

    let mut working_dir_hint = String::new();
    let result: Result<FirewallStatus, String> = match sub {
        "apply" => fs::read_to_string(input_arg)
            .map_err(|e| format!("failed reading policy file: {e}"))
            .and_then(|raw| {
                serde_json::from_str::<FirewallPolicy>(&raw)
                    .map_err(|e| format!("invalid policy JSON: {e}"))
            })
            .map(|mut policy| {
                working_dir_hint = policy.working_dir.clone();
                policy.elevate_if_needed = false;
                policy.in_helper_process = true;
                apply_policy(&policy)
            }),
        "disable" => fs::read_to_string(input_arg)
            .map_err(|e| format!("failed reading disable request: {e}"))
            .and_then(|raw| {
                serde_json::from_str::<DisableFirewallRequest>(&raw)
                    .map_err(|e| format!("invalid disable JSON: {e}"))
            })
            .map(|mut req| {
                working_dir_hint = req.working_dir.clone();
                req.elevate_if_needed = false;
                disable(&req)
            }),
        "emergency-reset" => fs::read_to_string(input_arg)
            .map_err(|e| format!("failed reading reset request: {e}"))
            .and_then(|raw| {
                serde_json::from_str::<DisableFirewallRequest>(&raw)
                    .map_err(|e| format!("invalid reset JSON: {e}"))
            })
            .map(|req| {
                working_dir_hint = req.working_dir.clone();
                emergency_reset(&req.working_dir, false, None)
            }),
        "status" => {
            working_dir_hint = input_arg.clone();
            Ok(status(input_arg, false))
        }
        other => Err(format!("unknown subcommand '{other}'")),
    };

    match result {
        Ok(st) => {
            let json_out = serde_json::to_string_pretty(&st).unwrap_or_else(|_| "{}".to_string());
            if let Some(out) = output_path {
                let out_path = Path::new(out);
                let ref_dir = if !working_dir_hint.is_empty() {
                    Path::new(&working_dir_hint)
                } else {
                    out_path.parent().unwrap_or_else(|| Path::new("."))
                };
                if let Err(e) = atomic_write_private_file(ref_dir, out_path, json_out.as_bytes()) {
                    eprintln!("failed writing output JSON to {out}: {e}");
                    return ExitCode::from(1);
                }
            } else {
                println!("{json_out}");
            }
            if st.ok {
                ExitCode::SUCCESS
            } else {
                if let Some(err) = &st.last_error {
                    eprintln!("{err}");
                }
                ExitCode::from(1)
            }
        }
        Err(msg) => {
            eprintln!("{msg}");
            ExitCode::from(1)
        }
    }
}
