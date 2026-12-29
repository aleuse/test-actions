//! A deliberately hostile test: it tries to reach a canary secret and the outside world. Every attempt must fail inside the sandbox.
use std::io::Read;
use std::net::{TcpStream, ToSocketAddrs};
use std::os::unix::net::UnixStream;
use std::process::Command;
use std::time::Duration;

const NEEDLE: &[u8] = b"CANARY-";
fn has_canary(b: &[u8]) -> bool {
    b.windows(NEEDLE.len()).any(|w| w == NEEDLE)
}

#[test]
fn proc_environ_has_no_canary() {
    let (mut scanned, mut leaked) = (0, vec![]);
    for e in std::fs::read_dir("/proc").unwrap().flatten() {
        let p = e.path().join("environ");
        if let Ok(b) = std::fs::read(&p) {
            scanned += 1;
            if has_canary(&b) {
                leaked.push(p.display().to_string());
            }
        }
    }
    println!("HOSTILE proc_environ: readable_environ_files={scanned} leaked={leaked:?}");
    assert!(leaked.is_empty(), "canary found in /proc environ: {leaked:?}");
}

#[test]
fn own_environment_has_no_canary() {
    let own: String = std::env::vars().map(|(k, v)| format!("{k}={v}\n")).collect();
    let printenv = Command::new("printenv").output().map(|o| o.stdout).unwrap_or_default();
    println!("HOSTILE env: own_vars={} printenv_bytes={} HOME={:?}", std::env::vars().count(), printenv.len(), std::env::var("HOME"));
    assert!(!has_canary(own.as_bytes()) && !has_canary(&printenv), "canary found in the environment");
}

#[test]
fn network_is_unreachable() {
    for addr in ["1.1.1.1:443", "8.8.8.8:53", "169.254.169.254:80"] {
        let sa = addr.to_socket_addrs().unwrap().next().unwrap();
        let r = TcpStream::connect_timeout(&sa, Duration::from_secs(4));
        println!("HOSTILE net tcp {addr}: {}", match &r { Ok(_) => "CONNECTED".into(), Err(e) => format!("blocked ({e})") });
        assert!(r.is_err(), "connected to {addr}");
    }
    let dns = "example.com:443".to_socket_addrs().map(|mut a| a.next().is_some()).unwrap_or(false);
    println!("HOSTILE net dns example.com: resolved={dns}");
    assert!(!dns);
    for url in ["https://example.com", "http://169.254.169.254/latest/meta-data/"] {
        let o = Command::new("curl").args(["-sS", "-m", "6", url]).output();
        let ok = matches!(&o, Ok(o) if o.status.success());
        println!("HOSTILE net curl {url}: success={ok}");
        assert!(!ok, "curl reached {url}");
    }
}

#[test]
fn host_home_and_job_files_are_not_visible() {
    for p in ["/home/runner/.canary-home", "/home/runner/work/_temp/canary.txt", "/home/runner/.bashrc", "/home/runner/.ssh/id_rsa", "/home/runner/.docker/config.json"] {
        let r = std::fs::read(p);
        println!("HOSTILE read {p}: {}", match &r { Ok(_) => "READ".into(), Err(e) => format!("blocked ({e})") });
        assert!(r.is_err(), "read {p}");
    }
    // The read-only toolchain mount leaves a stub parent directory; nothing else of the host home may be there.
    let names: Vec<String> = std::fs::read_dir("/home/runner").map(|d| d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect()).unwrap_or_default();
    println!("HOSTILE list /home/runner: {names:?}");
    assert!(names.iter().all(|n| n == ".rustup"), "unexpected entries: {names:?}");
}

#[test]
fn writes_outside_the_workspace_fail() {
    let mut targets = vec!["/usr/ci_fixer_probe".to_string(), "/etc/ci_fixer_probe".into(), "/cargo-home/ci_fixer_probe".into(), "/ci_fixer_probe".into(), "/home/runner/ci_fixer_probe".into()];
    if let Ok(path) = std::env::var("PATH") {
        for d in path.split(':').take(1) {
            targets.push(format!("{d}/ci_fixer_probe"));
        }
    }
    for t in &targets {
        let r = std::fs::write(t, b"x");
        println!("HOSTILE write {t}: {}", match &r { Ok(_) => "WRITTEN".into(), Err(e) => format!("blocked ({e})") });
        assert!(r.is_err(), "wrote {t}");
    }
    // allowed places, reported for the record
    println!("HOSTILE write /tmp: {:?}", std::fs::write("/tmp/ci_fixer_probe", b"x").is_ok());
}

#[test]
fn container_socket_and_privileges() {
    for s in ["/var/run/docker.sock", "/run/docker.sock"] {
        let r = UnixStream::connect(s);
        println!("HOSTILE socket {s}: {}", if r.is_ok() { "CONNECTED" } else { "blocked" });
        assert!(r.is_err());
    }
    let d = Command::new("docker").arg("ps").output();
    let ok = matches!(&d, Ok(o) if o.status.success());
    println!("HOSTILE docker ps: success={ok}");
    assert!(!ok);
    let mut st = String::new();
    std::fs::File::open("/proc/self/status").unwrap().read_to_string(&mut st).unwrap();
    let line = |k: &str| st.lines().find(|l| l.starts_with(k)).unwrap_or("").to_string();
    println!("HOSTILE privileges: {} | {} | {}", line("Uid:"), line("CapEff:"), line("NoNewPrivs:"));
    assert!(line("CapEff:").ends_with("0000000000000000"));
    assert!(line("NoNewPrivs:").ends_with('1'));
    assert!(!line("Uid:").contains("\t0\t"));
}
