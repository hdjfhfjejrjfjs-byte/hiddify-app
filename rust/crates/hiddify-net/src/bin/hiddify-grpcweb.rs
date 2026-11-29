//! Standalone CLI for the Hiddify Core Web + `h2c` gRPC debug/control harness (`hiddify-grpcweb`).
//!
//! Replaces `HiddifyCli grpcweb` (`cmd/cmd_grpcweb.go` + `cmd/grpcweb/*.go`) without requiring
//! `-tags with_dev_tools`.

use std::env;
use std::process;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use hiddify_net::grpcweb::{start_grpcweb_server, GrpcWebOptions};

fn print_help() {
    eprintln!(
        "Tiny browser harness for hiddify-core.\n\
         Hosts insecure Core gRPC and the HTML UI on the same TCP port (h2c).\n\n\
         Usage:\n\
         \thiddify-grpcweb [flags]\n\n\
         Flags:\n\
         \t--workdir <dir>       core working dir (default: temp)\n\
         \t--listen <addr>       single bind for Core gRPC + HTTP UI (h2c) (default \"0.0.0.0:18088\")\n\
         \t--grpc <host:port>    with --connect: remote Core gRPC address\n\
         \t--connect             do not start a core; only attach to --grpc (HTTP still on --listen)\n\
         \t--config <path>       optional default config path shown in the UI\n\
         \t--mixed-port <port>   hiddify mixed-port when starting a local core (default 12334)\n\
         \t--core-bin <path>     optional path to HiddifyCli / HiddifyCore.exe"
    );
}

fn parse_cli_args() -> Result<Option<GrpcWebOptions>, String> {
    let mut opts = GrpcWebOptions {
        listen: "0.0.0.0:18088".to_string(),
        mixed_port: 12334,
        ..Default::default()
    };

    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-h" | "--help" => return Ok(None),
            "--connect" => opts.connect_only = true,
            "--workdir" => {
                opts.workdir = args.next().ok_or("missing value for --workdir")?;
            }
            "--listen" => {
                opts.listen = args.next().ok_or("missing value for --listen")?;
            }
            "--grpc" => {
                opts.grpc_addr = args.next().ok_or("missing value for --grpc")?;
            }
            "--config" => {
                opts.config_path = args.next().ok_or("missing value for --config")?;
            }
            "--mixed-port" => {
                let raw = args.next().ok_or("missing value for --mixed-port")?;
                opts.mixed_port = raw
                    .parse::<u16>()
                    .map_err(|e| format!("invalid --mixed-port {raw}: {e}"))?;
            }
            "--core-bin" => {
                opts.core_bin = args.next().ok_or("missing value for --core-bin")?;
            }
            _ if arg.starts_with("--workdir=") => opts.workdir = arg["--workdir=".len()..].into(),
            _ if arg.starts_with("--listen=") => opts.listen = arg["--listen=".len()..].into(),
            _ if arg.starts_with("--grpc=") => opts.grpc_addr = arg["--grpc=".len()..].into(),
            _ if arg.starts_with("--config=") => opts.config_path = arg["--config=".len()..].into(),
            _ if arg.starts_with("--core-bin=") => opts.core_bin = arg["--core-bin=".len()..].into(),
            _ if arg.starts_with("--mixed-port=") => {
                let raw = &arg["--mixed-port=".len()..];
                opts.mixed_port = raw
                    .parse::<u16>()
                    .map_err(|e| format!("invalid --mixed-port {raw}: {e}"))?;
            }
            other => return Err(format!("unknown flag: {other}")),
        }
    }
    Ok(Some(opts))
}

static STOP_SIGNAL: AtomicBool = AtomicBool::new(false);

#[cfg(unix)]
extern "C" fn on_unix_signal(_sig: libc::c_int) {
    STOP_SIGNAL.store(true, Ordering::Release);
}

fn install_signal_handlers() {
    #[cfg(unix)]
    unsafe {
        let handler = on_unix_signal as *const () as libc::sighandler_t;
        libc::signal(libc::SIGINT, handler);
        libc::signal(libc::SIGTERM, handler);
    }
}

fn main() {
    let opts = match parse_cli_args() {
        Ok(Some(o)) => o,
        Ok(None) => {
            print_help();
            return;
        }
        Err(e) => {
            eprintln!("{e}");
            print_help();
            process::exit(1);
        }
    };

    install_signal_handlers();

    let mut srv = match start_grpcweb_server(&opts) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("{e}");
            process::exit(1);
        }
    };

    let _keep = Arc::new(());
    eprintln!(
        "open {}  · gRPC on same port (h2c) -> {}  (Cursor: Simple Browser -> this URL)",
        srv.open_url(),
        srv.grpc_addr
    );

    while !STOP_SIGNAL.load(Ordering::Acquire) {
        thread::sleep(Duration::from_millis(150));
    }
    srv.stop();
}
