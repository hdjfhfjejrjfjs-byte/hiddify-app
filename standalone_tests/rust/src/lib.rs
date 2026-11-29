//! Shared imports prelude for the decoupled standalone Rust test suite.

pub mod prelude {
    pub use std::collections::{BTreeMap, HashMap, HashSet};
    pub use std::ffi::{CStr, CString};
    pub use std::fs::{self, File};
    pub use std::io::{self, BufRead, BufReader, Cursor, Read, Write};
    pub use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream};
    pub use std::path::{Path, PathBuf};
    pub use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    pub use std::sync::{Arc, Mutex};
    pub use std::thread;
    pub use std::time::{Duration, Instant};

    pub use base64::engine::general_purpose::{
        STANDARD as BASE64_STANDARD, URL_SAFE_NO_PAD as BASE64_URL_SAFE_NO_PAD,
    };
    pub use base64::Engine;
    pub use rand::rngs::OsRng;
    pub use rand::Rng;
    pub use rustls::{RootCertStore, StreamOwned};
    pub use serde_json::{json, Map, Value};
    pub use sha2::{Digest, Sha256};
}
