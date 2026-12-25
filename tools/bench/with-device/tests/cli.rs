//! Behavioural tests: spawn the REAL binary, because the properties that matter here are
//! process properties — what the kernel does with an flock when a holder is SIGKILLed, whether
//! a blocked claimant is still holding something else, whether a refused claim ran anything.
//! None of that is observable from inside a unit test.
//!
//! Each test gets its own BENCH_LOCKDIR and its own registry, so they are order-independent
//! and can run in parallel (cargo's default) without claiming each other's devices.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

const BIN: &str = env!("CARGO_BIN_EXE_with-device");

struct Bench {
    dir: PathBuf,
    reg: PathBuf,
}

impl Bench {
    fn new(tag: &str) -> Bench {
        // Shell-safe by construction: this path is interpolated into `sh -c` by `hold`, and
        // an earlier version used `{:?}` of ThreadId — which renders as `ThreadId(12)`. The
        // parentheses are shell syntax, so every holder command died at parse time and the
        // failure surfaced as "holder never acquired", pointing at the tool rather than at
        // the test that broke it.
        static N: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "wd-test-{}-{}-{}",
            tag,
            std::process::id(),
            N.fetch_add(1, Ordering::SeqCst)
        ));
        assert!(
            !dir.to_str()
                .unwrap()
                .contains(['(', ')', ' ', '$', '\'', '"']),
            "test scratch path is not shell-safe: {dir:?}"
        );
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let reg = dir.join("devices.yaml");
        fs::write(
            &reg,
            "devices:\n  dev-a:\n    what: synthetic\n  dev-b:\n    what: synthetic\n  dev-c:\n    what: synthetic\n",
        )
        .unwrap();
        Bench { dir, reg }
    }

    /// Rewrite this bench's registry so `dev-a` also answers to `dev-a-old`. Used by the alias
    /// tests; kept as a mutation of the SAME fixture the other tests use so an alias cannot be
    /// tested against a registry shape the tool never otherwise sees.
    fn with_alias(&self) -> &Bench {
        fs::write(
            &self.reg,
            "devices:\n  dev-a:\n    what: synthetic\n    aliases: [dev-a-old]\n  dev-b:\n    what: synthetic\n  dev-c:\n    what: synthetic\n",
        )
        .unwrap();
        self
    }

    fn cmd(&self) -> Command {
        let mut c = Command::new(BIN);
        c.env("BENCH_LOCKDIR", self.dir.join("locks"))
            .env("BENCH_WHO", "test");
        c
    }

    /// A full invocation with our registry wired in.
    fn run(&self, devices: &[&str], extra: &[&str], command: &[&str]) -> Output {
        let mut c = self.cmd();
        c.args(devices)
            .args(["--registry", self.reg.to_str().unwrap()])
            .args(extra)
            .arg("--")
            .args(command);
        c.output().unwrap()
    }

    /// Spawn a holder and return only once it DEMONSTRABLY holds the lock.
    ///
    /// Polling with a real claim (`run(...) == 3`) looks like the obvious readiness check and
    /// is a race: the probe competes with the holder for the same lock, and when the probe
    /// wins, the holder is the one refused — so the device is never held, the probe never
    /// sees 3, and the test fails for a reason that has nothing to do with the tool. Instead
    /// the holder touches a marker AFTER acquiring; waiting on that observes the state
    /// without perturbing it.
    fn hold(&self, devices: &[&str], purpose: &str, secs: u32) -> std::process::Child {
        let marker = self.dir.join(format!("held-{}", devices.join("-")));
        let _ = fs::remove_file(&marker);
        let child = self.spawn(
            devices,
            &["--purpose", purpose],
            &[
                "sh",
                "-c",
                &format!("touch {}; sleep {}", marker.display(), secs),
            ],
        );
        assert!(
            wait_until(Duration::from_secs(20), || marker.exists()),
            "holder never acquired {devices:?}"
        );
        child
    }

    fn spawn(&self, devices: &[&str], extra: &[&str], command: &[&str]) -> std::process::Child {
        let mut c = self.cmd();
        c.args(devices)
            .args(["--registry", self.reg.to_str().unwrap()])
            .args(extra)
            .arg("--")
            .args(command)
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        c.spawn().unwrap()
    }
}

impl Drop for Bench {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn rc(o: &Output) -> i32 {
    o.status.code().unwrap_or(-1)
}

/// Wait for a predicate rather than sleeping a guessed interval — a fixed sleep is how these
/// tests become flaky on a loaded CI runner.
fn wait_until(timeout: Duration, mut f: impl FnMut() -> bool) -> bool {
    let end = Instant::now() + timeout;
    while Instant::now() < end {
        if f() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    f()
}

// ── the core promise ─────────────────────────────────────────────────────────────────────

#[test]
fn a_free_device_runs_the_command_and_passes_its_exit_code_through() {
    let b = Bench::new("passthrough");
    assert_eq!(rc(&b.run(&["dev-a"], &[], &["true"])), 0);
    assert_eq!(rc(&b.run(&["dev-a"], &[], &["sh", "-c", "exit 42"])), 42);
    let o = b.run(&["dev-a"], &[], &["echo", "hello"]);
    assert_eq!(String::from_utf8_lossy(&o.stdout).trim(), "hello");
}

/// Exit code 3 must mean NOTHING RAN. A refusal that half-ran the command would be worse than
/// no lock at all, so this asserts absence of a side effect rather than just the code.
#[test]
fn a_busy_device_refuses_with_3_and_runs_nothing() {
    let b = Bench::new("busy");
    let marker = b.dir.join("side-effect");
    let mut holder = b.hold(&["dev-a"], "holding", 30);

    let o = b.run(
        &["dev-a"],
        &[],
        &["sh", "-c", &format!("touch {}", marker.display())],
    );
    assert_eq!(rc(&o), 3);
    assert!(
        !marker.exists(),
        "the command ran despite the claim being refused"
    );
    assert!(String::from_utf8_lossy(&o.stderr).contains("Nothing was run"));

    let _ = holder.kill();
    let _ = holder.wait();
}

/// The reason this is an flock and not a reservation file: a holder that dies violently must
/// not leave the bench locked. No reaper, no stale-lock timeout, nothing to remember.
#[test]
fn a_sigkilled_holder_releases_immediately() {
    let b = Bench::new("sigkill");
    let mut victim = b.hold(&["dev-a"], "about to die", 60);
    assert_eq!(
        rc(&b.run(&["dev-a"], &[], &["true"])),
        3,
        "precondition: held"
    );
    victim.kill().unwrap();
    victim.wait().unwrap();
    assert!(
        wait_until(Duration::from_secs(5), || {
            rc(&b.run(&["dev-a"], &[], &["true"])) == 0
        }),
        "device still locked after the holder was SIGKILLed"
    );
}

// ── multi-device ─────────────────────────────────────────────────────────────────────────

/// The property AFD-083 identified as the load-bearing one, and which `--self-test` does NOT
/// check: a claimant blocked on one device must not be sitting on the others meanwhile.
/// Without this, a process waiting on the vehicle would silently pin the debug probe.
#[test]
fn a_blocked_claimant_holds_nothing_while_it_waits() {
    let b = Bench::new("nohold");
    // Someone holds dev-b.
    let mut holder = b.hold(&["dev-b"], "holds b", 4);

    // A second claimant wants a AND b, and is willing to wait.
    let mut waiter = b.spawn(&["dev-a", "dev-b"], &["--wait", "20"], &["true"]);

    // While it waits, dev-a must remain claimable by a third party.
    assert!(
        wait_until(Duration::from_secs(3), || {
            rc(&b.run(&["dev-a"], &[], &["true"])) == 0
        }),
        "the waiting claimant pinned dev-a, which it is not using"
    );

    let _ = holder.wait();
    assert_eq!(waiter.wait().unwrap().code(), Some(0));
}

/// Two processes, the same two devices, opposite order. Under a naive hold-and-wait design
/// this is the textbook cycle.
#[test]
fn opposite_order_claims_do_not_deadlock() {
    let b = Bench::new("deadlock");
    let t0 = Instant::now();
    let mut p1 = b.spawn(&["dev-a", "dev-b"], &["--wait", "20"], &["sleep", "1"]);
    let mut p2 = b.spawn(&["dev-b", "dev-a"], &["--wait", "20"], &["sleep", "1"]);
    let c1 = p1.wait().unwrap().code();
    let c2 = p2.wait().unwrap().code();
    let elapsed = t0.elapsed();
    assert_eq!((c1, c2), (Some(0), Some(0)));
    assert!(
        elapsed < Duration::from_secs(15),
        "took {elapsed:?} — that is the --wait deadline expiring, i.e. a real deadlock that \
timed out rather than one that never formed"
    );
}

/// Naming a device twice must not make a process block on itself.
#[test]
fn a_repeated_device_does_not_self_block() {
    let b = Bench::new("repeat");
    assert_eq!(rc(&b.run(&["dev-a", "dev-a", "dev-a"], &[], &["true"])), 0);
}

/// Claiming several devices is all-or-nothing: if any one is busy, none is held afterwards.
#[test]
fn a_partial_failure_leaves_nothing_claimed() {
    let b = Bench::new("partial");
    let mut holder = b.hold(&["dev-c"], "holds c", 30);
    assert_eq!(rc(&b.run(&["dev-a", "dev-b", "dev-c"], &[], &["true"])), 3);
    // a and b must be untouched by that failed attempt
    assert_eq!(rc(&b.run(&["dev-a"], &[], &["true"])), 0);
    assert_eq!(rc(&b.run(&["dev-b"], &[], &["true"])), 0);
    let _ = holder.kill();
    let _ = holder.wait();
}

// ── --wait ───────────────────────────────────────────────────────────────────────────────

#[test]
fn wait_blocks_then_succeeds_once_the_holder_is_done() {
    let b = Bench::new("wait-ok");
    let mut holder = b.hold(&["dev-a"], "brief holder", 2);
    let t0 = Instant::now();
    let o = b.run(&["dev-a"], &["--wait", "20"], &["true"]);
    assert_eq!(rc(&o), 0);
    assert!(
        t0.elapsed() > Duration::from_millis(200),
        "did not actually wait"
    );
    let _ = holder.wait();
}

#[test]
fn wait_gives_up_with_3_when_the_deadline_passes() {
    let b = Bench::new("wait-timeout");
    let mut holder = b.hold(&["dev-a"], "long holder", 30);
    let t0 = Instant::now();
    assert_eq!(rc(&b.run(&["dev-a"], &["--wait", "1"], &["true"])), 3);
    assert!(t0.elapsed() >= Duration::from_secs(1));
    let _ = holder.kill();
    let _ = holder.wait();
}

// ── the registry is authoritative ────────────────────────────────────────────────────────

/// AFD-082: a typo used to create its own lock file and exclude nobody, leaving both agents
/// believing they held the device.
#[test]
fn an_unregistered_name_is_refused_and_creates_no_lock() {
    let b = Bench::new("typo");
    let o = b.run(&["dev-typo"], &[], &["true"]);
    assert_eq!(rc(&o), 2);
    assert!(String::from_utf8_lossy(&o.stderr).contains("UNKNOWN DEVICE"));
    let stray = b.dir.join("locks").join("dev-typo.lock");
    assert!(!stray.exists(), "a refused name still created {stray:?}");
}

/// An attribute key must not be usable as a device name.
#[test]
fn a_registry_attribute_is_not_a_device() {
    let b = Bench::new("attr");
    assert_eq!(rc(&b.run(&["what"], &[], &["true"])), 2);
}

/// Fail closed. With no registry anywhere, refusing is correct; accepting any name would be a
/// lock that excludes nobody.
#[test]
fn no_registry_at_all_refuses_rather_than_accepting_anything() {
    let b = Bench::new("noreg");
    let empty = b.dir.join("empty");
    fs::create_dir_all(&empty).unwrap();
    let o = b
        .cmd()
        .current_dir(&empty)
        .env("HOME", &empty)
        .env_remove("BENCH_REGISTRY")
        .args(["dev-a", "--", "true"])
        .output()
        .unwrap();
    assert_eq!(rc(&o), 2);
    assert!(String::from_utf8_lossy(&o.stderr).contains("no device registry found"));
}

// ── CLI baseline (pulseengine-cli-conventions) ───────────────────────────────────────────

#[test]
fn version_help_and_unknown_flag_match_the_toolchain_baseline() {
    let v = Command::new(BIN).arg("--version").output().unwrap();
    assert_eq!(rc(&v), 0);
    assert_eq!(
        String::from_utf8_lossy(&v.stdout).trim(),
        format!("with-device {}", env!("CARGO_PKG_VERSION"))
    );
    assert_eq!(rc(&Command::new(BIN).arg("-V").output().unwrap()), 0);
    assert_eq!(rc(&Command::new(BIN).arg("--help").output().unwrap()), 0);
    assert_eq!(rc(&Command::new(BIN).arg("-h").output().unwrap()), 0);

    let u = Command::new(BIN)
        .args(["--nope", "--", "true"])
        .output()
        .unwrap();
    assert_eq!(rc(&u), 2, "unknown flag must exit 2");
    assert!(
        String::from_utf8_lossy(&u.stderr).contains("usage:"),
        "usage goes to stderr"
    );
    assert!(u.stdout.is_empty(), "usage errors must not write to stdout");
}

/// The bug the unit suite caught, asserted end-to-end on the real binary: a wrapped command
/// containing a flag with-device also understands must still RUN. 0.2.0 printed its own
/// version and exited 0 without running anything.
#[test]
fn a_wrapped_command_may_contain_flags_with_device_also_understands() {
    let b = Bench::new("hijack");
    for flag in ["--version", "-V", "-h", "--help", "--status", "--self-test"] {
        // NOT `echo <flag>`: GNU coreutils `echo` interprets `--version` and `--help`
        // ITSELF, so on Linux the assertion failed while passing on macOS, where BSD echo
        // prints the literal. That is a divergence in the test, not the tool — the flag had
        // been passed through correctly and the wrapped program then acted on it. Here the
        // flag arrives as `$1` to `sh`, which no program interprets, so what is asserted is
        // exactly the property under test: with-device did not consume it.
        let o = b.run(
            &["dev-a"],
            &[],
            &["sh", "-c", "printf 'ran:%s' \"$1\"", "sh", flag],
        );
        assert_eq!(rc(&o), 0, "`{flag}` in the command changed the exit code");
        assert_eq!(
            String::from_utf8_lossy(&o.stdout),
            format!("ran:{flag}"),
            "`{flag}` after `--` was interpreted by with-device instead of being passed on"
        );
    }
}

#[test]
fn status_reports_a_live_claim_and_json_is_parseable() {
    let b = Bench::new("status");
    let mut holder = b.hold(&["dev-a"], "a-reason", 30);

    let o = b.cmd().args(["--status"]).output().unwrap();
    let text = String::from_utf8_lossy(&o.stdout).to_string();
    assert!(text.contains("dev-a"));
    assert!(
        text.contains("CLAIMED"),
        "status did not show the live claim: {text}"
    );
    assert!(
        text.contains("a-reason"),
        "status did not name the purpose: {text}"
    );

    let j = b
        .cmd()
        .args(["--status", "--format", "json"])
        .output()
        .unwrap();
    let jt = String::from_utf8_lossy(&j.stdout).to_string();
    assert!(jt.starts_with("{\"devices\":["), "unexpected json: {jt}");
    assert!(
        jt.contains("\"state\":\"claimed\""),
        "unexpected json: {jt}"
    );
    // Balanced braces/brackets is a cheap structural check that needs no json dependency.
    assert_eq!(jt.matches('{').count(), jt.matches('}').count());
    assert_eq!(jt.matches('[').count(), jt.matches(']').count());

    let _ = holder.kill();
    let _ = holder.wait();
}

/// The shipped field check must keep passing — it is what gale and the Pi can run without a
/// source tree. It uses its own registry and the default lock dir, so give it a private one.
#[test]
fn the_shipped_self_test_passes() {
    let dir = std::env::temp_dir().join(format!("wd-selftest-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    let o = Command::new(BIN)
        .arg("--self-test")
        .env("BENCH_LOCKDIR", &dir)
        .output()
        .unwrap();
    let text = String::from_utf8_lossy(&o.stdout);
    assert_eq!(rc(&o), 0, "self-test failed:\n{text}");
    assert!(text.contains("self-test: PASS"));
    let _ = fs::remove_dir_all(&dir);
}

/// A claim must not survive the command: the holder file is cleaned up and the device is free.
#[test]
fn the_claim_ends_when_the_command_ends() {
    let b = Bench::new("lifetime");
    assert_eq!(
        rc(&b.run(&["dev-a"], &["--purpose", "brief"], &["true"])),
        0
    );
    let holder = b.dir.join("locks").join("dev-a.holder");
    assert!(
        !Path::new(&holder).exists(),
        "holder record outlived the command"
    );
    assert_eq!(rc(&b.run(&["dev-a"], &[], &["true"])), 0);
}

/// The claim must be PROVABLE by the wrapped command, not merely true.
///
/// This exists because on 2026-09-05 jess touched the shared Pixhawk five times without a
/// claim in one session — every one of them while chasing a bug, which is exactly when
/// nobody is thinking about bench etiquette. A rule that only holds when you remember it is
/// not a control. Exporting the claim lets any script assert its own precondition.
#[test]
fn the_wrapped_command_can_prove_it_is_claimed() {
    let b = Bench::new("claimenv");
    let o = b.run(
        &["dev-b", "dev-a"],
        &[],
        &["sh", "-c", "printf %s \"$WITH_DEVICE_CLAIM\""],
    );
    assert_eq!(rc(&o), 0);
    // sorted and deduped, matching acquisition order — not the order given on the CLI
    assert_eq!(String::from_utf8_lossy(&o.stdout), "dev-a,dev-b");
}

#[test]
fn require_claim_passes_inside_a_claim_and_fails_outside_it() {
    let b = Bench::new("require");
    let me = BIN;

    // Outside any claim: must refuse, and say what to do about it.
    let out = Command::new(me)
        .args(["--require-claim", "dev-a"])
        .env_remove("WITH_DEVICE_CLAIM")
        .output()
        .unwrap();
    assert_eq!(rc(&out), 2, "unclaimed --require-claim must fail");
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(
        err.contains("NOT UNDER A CLAIM"),
        "unhelpful message: {err}"
    );
    assert!(
        err.contains("with-device dev-a"),
        "does not say how to fix it: {err}"
    );

    // Inside a claim on the right device: must pass.
    let ok = b.run(&["dev-a"], &[], &[me, "--require-claim", "dev-a"]);
    assert_eq!(rc(&ok), 0, "claimed --require-claim must pass");

    // Inside a claim on a DIFFERENT device: must still refuse. Holding something is not
    // holding the thing you are about to drive.
    let wrong = b.run(&["dev-a"], &[], &[me, "--require-claim", "dev-b"]);
    assert_eq!(
        rc(&wrong),
        2,
        "a claim on the wrong device must not satisfy the assertion"
    );
}

/// Nesting must not hide the outer claim from the inner command, or a script that legitimately
/// wraps another would start failing its own assertion.
#[test]
fn a_nested_claim_unions_rather_than_replaces() {
    let b = Bench::new("nested");
    let o = b.run(
        &["dev-a"],
        &[],
        &[
            BIN,
            "dev-b",
            "--registry",
            b.reg.to_str().unwrap(),
            "--",
            "sh",
            "-c",
            "printf %s \"$WITH_DEVICE_CLAIM\"",
        ],
    );
    assert_eq!(rc(&o), 0);
    assert_eq!(String::from_utf8_lossy(&o.stdout), "dev-a,dev-b");
}

// ── aliases take the SAME lock (jess#266) ───────────────────────────────────────────────────
//
// The unit tests show the NAME resolves. These show the LOCK is shared, which is the property the
// rename depends on and the only one an operator cares about: "it maps" is not "it excludes".

/// THE POINT OF ALIASES. A holder claiming the canonical name must refuse a claimant arriving
/// under the old one. If this failed, the two agents mid-rename would each hold their own file
/// and both believe they had the board — AFD-082, reached by renaming correctly.
#[test]
fn an_alias_contends_for_the_same_lock_as_its_canonical_name() {
    let b = Bench::new("alias-busy");
    b.with_alias();
    let mut holder = b.hold(&["dev-a"], "canonical holds it", 30);
    let o = b.run(&["dev-a-old"], &[], &["true"]);
    assert_eq!(
        rc(&o),
        3,
        "the alias must be REFUSED while the canonical name is held"
    );
    let _ = holder.kill();
    let _ = holder.wait();
}

/// And the reverse direction, so the sharing is not an artefact of which name got there first.
#[test]
fn the_canonical_name_is_refused_while_the_alias_holds_it() {
    let b = Bench::new("alias-busy-rev");
    b.with_alias();
    let mut holder = b.hold(&["dev-a-old"], "alias holds it", 30);
    let o = b.run(&["dev-a"], &[], &["true"]);
    assert_eq!(
        rc(&o),
        3,
        "the canonical name must be REFUSED while the alias is held"
    );
    let _ = holder.kill();
    let _ = holder.wait();
}

/// THE NEGATIVE CONTROL, and the one that makes the two tests above mean something. A
/// canonicaliser that collapsed every name to one key would pass both of them and make every
/// lock exclude every other device. A DIFFERENT board must still be free.
#[test]
fn an_unrelated_device_is_still_free_while_an_alias_is_held() {
    let b = Bench::new("alias-nc");
    b.with_alias();
    let mut holder = b.hold(&["dev-a-old"], "alias holds dev-a", 30);
    let o = b.run(&["dev-b"], &[], &["true"]);
    assert_eq!(
        rc(&o),
        0,
        "a different board must remain claimable; collapsing all names to one key is vacuous \
in the opposite direction. stderr: {}",
        String::from_utf8_lossy(&o.stderr)
    );
    let _ = holder.kill();
    let _ = holder.wait();
}

/// One lock FILE, not two. The exclusion tests above would also pass if the tool locked both
/// files, so name the mechanism directly: after a claim under the alias, only the canonical
/// lock exists.
#[test]
fn the_alias_creates_no_lock_file_of_its_own() {
    let b = Bench::new("alias-onefile");
    b.with_alias();
    let mut holder = b.hold(&["dev-a-old"], "alias holds it", 30);
    let locks = b.dir.join("locks");
    assert!(
        locks.join("dev-a.lock").exists(),
        "the canonical lock must exist"
    );
    assert!(
        !locks.join("dev-a-old.lock").exists(),
        "an alias must NOT get its own lock file — that is the vacuous lock"
    );
    let _ = holder.kill();
    let _ = holder.wait();
}

/// Resolution must be VISIBLE. A command that silently locks something other than what was typed
/// is worse than one that refuses, because the operator's mental model stays wrong.
#[test]
fn the_alias_resolution_is_reported() {
    let b = Bench::new("alias-says");
    b.with_alias();
    let o = b.run(&["dev-a-old"], &[], &["true"]);
    assert_eq!(rc(&o), 0);
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(
        err.contains("dev-a-old") && err.contains("alias") && err.contains("dev-a"),
        "must say which name it actually claimed, got: {err}"
    );
}

/// Two names for ONE board on one command line must not be a self-block. `claim_all` takes locks
/// in sorted order, so the duplicate is deduplicated where it is visible rather than relying on
/// flock's same-fd behaviour.
#[test]
fn an_alias_and_its_canonical_name_together_do_not_self_block() {
    let b = Bench::new("alias-dup");
    b.with_alias();
    let o = b.run(&["dev-a", "dev-a-old"], &[], &["true"]);
    assert_eq!(
        rc(&o),
        0,
        "naming a board twice must not deadlock or refuse. stderr: {}",
        String::from_utf8_lossy(&o.stderr)
    );
}

/// An AMBIGUOUS registry is refused at run time too, not only in CI. `with-device` is what a
/// script actually invokes, and a registry edited on a host CI never sees must still fail closed.
#[test]
fn an_ambiguous_registry_is_refused() {
    let b = Bench::new("alias-ambig");
    fs::write(
        &b.reg,
        "devices:\n  dev-a:\n    aliases: [dev-b]\n  dev-b:\n    what: synthetic\n",
    )
    .unwrap();
    let o = b.run(&["dev-a"], &[], &["true"]);
    assert_eq!(rc(&o), 2, "an ambiguous registry is a usage refusal");
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(err.contains("ambiguous"), "must name the problem: {err}");
}

// ── jess#280: an unreadable lockdir must say CANNOT DETERMINE, not BUSY ─────────────────────
//
// On bench-host-C the lockdir is `pi:pi` and the standard account is `r`, so an exclusive flock
// could not be taken and EVERY device reported busy forever. It failed closed, which is the right
// direction — but "I cannot tell" rendered as "it is claimed" is absence-looks-like-data in a
// safety tool, and it sent the reporter hunting a holder (`pid 4827`) that was not running.
//
// The pair below is the point: both outcomes refuse, and they must refuse DIFFERENTLY.

#[test]
fn an_unwritable_lock_file_is_undetermined_not_busy() {
    // MODELS THE REAL CASE: on bench-host-C the lock files were created by `pi` and the standard
    // account `r` cannot write them. A read-only lock file reproduces that exactly without
    // needing a second account.
    //
    // NOTE WHY THIS IS NOT "seal the lockdir": an earlier version of this test chmod'd the
    // DIRECTORY to 0o500, and the fix legitimately widened it straight back — the test user owns
    // it, so re-opening it is correct behaviour. The test was the wrong model, not the fix. A
    // lock FILE is not re-chmod'd before the open, which is the code path the bug was in.
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("eacces");
    let locks = b.dir.join("locks");
    std::fs::create_dir_all(&locks).unwrap();
    let lf = locks.join("dev-a.lock");
    std::fs::write(&lf, b"").unwrap();
    std::fs::set_permissions(&lf, std::fs::Permissions::from_mode(0o444)).unwrap();

    let o = b.run(&["dev-a"], &[], &["true"]);
    let _ = std::fs::set_permissions(&lf, std::fs::Permissions::from_mode(0o666));
    let err = String::from_utf8_lossy(&o.stderr).to_string();
    assert_eq!(
        rc(&o),
        4,
        "an unwritable lock file must exit 4 (CANNOT DETERMINE), not 3 (BUSY). stderr: {err}"
    );
    assert!(
        err.contains("CANNOT DETERMINE"),
        "must say so in words: {err}"
    );
    assert!(
        err.contains("not writable") || err.contains("Permission denied"),
        "must name the cause so the operator fixes the file: {err}"
    );
    assert!(
        !err.contains("DEVICE BUSY"),
        "must NOT claim the device is busy — that is the bug: {err}"
    );
}

#[test]
fn an_uncreatable_lockdir_is_also_undetermined() {
    // The other way the state can be unreadable: the lockdir cannot be created at all. Sealing
    // the PARENT works here because the tool never chmods a parent.
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("nodir");
    let parent = b.dir.join("sealed");
    std::fs::create_dir_all(&parent).unwrap();
    std::fs::set_permissions(&parent, std::fs::Permissions::from_mode(0o500)).unwrap();

    let mut c = Command::new(BIN);
    c.env("BENCH_LOCKDIR", parent.join("locks"))
        .env("BENCH_WHO", "test")
        .args(["dev-a", "--registry", b.reg.to_str().unwrap(), "--", "true"]);
    let o = c.output().unwrap();
    let _ = std::fs::set_permissions(&parent, std::fs::Permissions::from_mode(0o700));
    let err = String::from_utf8_lossy(&o.stderr).to_string();
    assert_eq!(rc(&o), 4, "must exit 4, not 3. stderr: {err}");
    assert!(err.contains("CANNOT DETERMINE"), "must say so: {err}");
    assert!(
        !err.contains("DEVICE BUSY"),
        "must not blame a holder: {err}"
    );
}

/// THE OTHER HALF. Without this, exiting 4 on everything would also pass the test above. A
/// genuinely held device must still be BUSY, with the holder named.
#[test]
fn a_genuinely_held_device_is_still_busy_not_undetermined() {
    let b = Bench::new("eacces-nc");
    let mut holder = b.hold(&["dev-a"], "really holding it", 30);
    let o = b.run(&["dev-a"], &[], &["true"]);
    let _ = holder.kill();
    let _ = holder.wait();
    let err = String::from_utf8_lossy(&o.stderr).to_string();
    assert_eq!(
        rc(&o),
        3,
        "a real claim must still exit 3 (BUSY). stderr: {err}"
    );
    assert!(err.contains("DEVICE BUSY"), "must say BUSY: {err}");
    assert!(
        !err.contains("CANNOT DETERMINE"),
        "a real claim is a real answer, not an unknown: {err}"
    );
}

/// `--self-test` must diagnose an unwritable lockdir UP FRONT rather than failing three checks in
/// a pattern that accuses its own locking — which is what jess#280 actually observed (3 of 5
/// failing, reading as "locks are never released").
#[test]
fn self_test_refuses_on_an_unwritable_lockdir_instead_of_blaming_the_locking() {
    // Sealing the PARENT, not the lockdir: the tool widens a lockdir it owns (correctly), so
    // sealing the lockdir would be the wrong model — see the note on the EACCES test above.
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("eacces-st");
    let parent = b.dir.join("sealed");
    std::fs::create_dir_all(&parent).unwrap();
    std::fs::set_permissions(&parent, std::fs::Permissions::from_mode(0o500)).unwrap();
    let mut c = Command::new(BIN);
    c.env("BENCH_LOCKDIR", parent.join("locks"))
        .env("BENCH_WHO", "test")
        .arg("--self-test");
    let o = c.output().unwrap();
    let _ = std::fs::set_permissions(&parent, std::fs::Permissions::from_mode(0o700));
    let all = format!(
        "{}{}",
        String::from_utf8_lossy(&o.stdout),
        String::from_utf8_lossy(&o.stderr)
    );
    assert_eq!(
        rc(&o),
        4,
        "must exit 4 (CANNOT RUN), not report locking failures. out: {all}"
    );
    assert!(
        all.contains("PRECONDITION FAIL"),
        "must name it a precondition: {all}"
    );
    assert!(
        all.contains("CANNOT RUN"),
        "must say it could not run: {all}"
    );
    assert!(
        all.contains("says nothing about the locking") || all.contains("not what is wrong"),
        "must explicitly exonerate the locking: {all}"
    );
    assert!(
        !all.contains("after release"),
        "must not run the checks it cannot meaningfully run: {all}"
    );
}

/// The lock file must come out GROUP- AND OTHER-WRITABLE, or the first account to claim a device
/// silently owns the interlock for everyone (jess#280's operational half). umask would otherwise
/// leave it 0644.
#[test]
fn lock_and_holder_files_are_writable_by_other_accounts() {
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("modes");
    let o = b.run(&["dev-a"], &["--purpose", "mode check"], &["true"]);
    assert_eq!(
        rc(&o),
        0,
        "claim failed: {}",
        String::from_utf8_lossy(&o.stderr)
    );
    let locks = b.dir.join("locks");

    let dmode = std::fs::metadata(&locks).unwrap().permissions().mode() & 0o7777;
    assert_eq!(
        dmode & 0o777,
        0o777,
        "lockdir must be world-writable, got {dmode:o}"
    );
    assert_eq!(
        dmode & 0o1000,
        0o1000,
        "lockdir must be STICKY so users cannot delete each \
other's locks, got {dmode:o}"
    );

    let lmode = std::fs::metadata(locks.join("dev-a.lock"))
        .unwrap()
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(
        lmode, 0o666,
        "lock file must be world-writable (an exclusive flock needs write \
access), got {lmode:o}"
    );
}

/// And it must never NARROW an existing path — otherwise running it could lock out an account
/// that was already using the directory.
#[test]
fn an_already_permissive_lockdir_is_not_narrowed() {
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("nonarrow");
    let locks = b.dir.join("locks");
    std::fs::create_dir_all(&locks).unwrap();
    std::fs::set_permissions(&locks, std::fs::Permissions::from_mode(0o1777)).unwrap();
    let o = b.run(&["dev-a"], &[], &["true"]);
    assert_eq!(
        rc(&o),
        0,
        "claim failed: {}",
        String::from_utf8_lossy(&o.stderr)
    );
    let after = std::fs::metadata(&locks).unwrap().permissions().mode() & 0o7777;
    assert_eq!(after, 0o1777, "mode was changed from 1777 to {after:o}");
}

/// `--status` MUST CARRY THE THIRD STATE IN ITS EXIT CODE TOO.
///
/// This is the jess#280 defect one level up, and it was found by running the FIXED binary on
/// bench-host-C: every device printed `UNKNOWN — Permission denied` and the process still
/// exited 0. A caller that branches on the exit code, or greps for `CLAIMED` and finds none,
/// reads "the board is clear" out of "nothing could be read" — which is exactly the
/// could-not-run/answered-no conflation the tri-state exists to prevent.
#[test]
fn status_exits_undetermined_when_it_could_not_read_a_device() {
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("statusunk");
    let locks = b.dir.join("locks");
    std::fs::create_dir_all(&locks).unwrap();
    let lf = locks.join("dev-a.lock");
    std::fs::write(&lf, b"").unwrap();
    std::fs::set_permissions(&lf, std::fs::Permissions::from_mode(0o444)).unwrap();

    let o = b.cmd().args(["--status"]).output().unwrap();
    let _ = std::fs::set_permissions(&lf, std::fs::Permissions::from_mode(0o666));
    let out = String::from_utf8_lossy(&o.stdout).to_string();
    let err = String::from_utf8_lossy(&o.stderr).to_string();
    assert!(
        out.contains("UNKNOWN"),
        "status must print UNKNOWN for an unreadable device: {out}"
    );
    assert_eq!(
        rc(&o),
        4,
        "an incomplete listing must exit 4, not 0 — exit 0 reads as 'the board is clear'. \
stdout: {out} stderr: {err}"
    );
    assert!(
        err.contains("INCOMPLETE"),
        "the exit must be explained on stderr: {err}"
    );
}

/// THE CONTROL THAT KEEPS THE ABOVE FROM BEING VACUOUS. If `--status` exited 4 whenever
/// anything was odd, the test above would pass while saying nothing. A listing that ANSWERED
/// for every device — here one genuinely claimed, which is the state most easily confused with
/// "unreadable" — must still exit 0. The two must differ in exactly this one variable.
#[test]
fn status_still_exits_zero_when_every_device_answered() {
    let b = Bench::new("statusok");
    let mut holder = b.hold(&["dev-a"], "a-reason", 30);

    let o = b.cmd().args(["--status"]).output().unwrap();
    let out = String::from_utf8_lossy(&o.stdout).to_string();
    assert!(
        out.contains("CLAIMED"),
        "fixture did not produce a live claim: {out}"
    );
    assert!(
        !out.contains("UNKNOWN"),
        "fixture unexpectedly produced an unreadable device: {out}"
    );
    assert_eq!(
        rc(&o),
        0,
        "a complete listing must still exit 0, claims and all: {out}"
    );
    let _ = holder.kill();
    let _ = holder.wait();
}

/// `--status` on a lockdir that isn't there or can't be read said "no claims" and exited 0, which
/// reads as "everything is free". Not knowing is an error, never free.
#[test]
fn status_of_a_missing_or_unreadable_lockdir_is_undetermined_not_no_claims() {
    use std::os::unix::fs::PermissionsExt;
    let b = Bench::new("status-dir");
    let locks = b.dir.join("no-such-dir");
    let status = |json: bool| {
        let mut c = Command::new(BIN);
        c.arg("--status").env("BENCH_LOCKDIR", &locks);
        if json {
            c.args(["--format", "json"]);
        }
        c.output().unwrap()
    };
    let refused = |o: &Output, what: &str| {
        let out = String::from_utf8_lossy(&o.stdout).to_string();
        assert_eq!(rc(o), 4, "{what}: exit code; stdout: {out}");
        assert!(!out.contains("no claims"), "{what}: {out}");
        assert!(!out.contains("\"devices\":[]"), "{what}: {out}");
        assert!(
            out.contains("UNKNOWN") || out.contains("\"error\""),
            "{what}: {out}"
        );
    };
    refused(&status(false), "missing");
    refused(&status(true), "missing, json");
    assert!(!locks.exists(), "asking must not create the lockdir");

    fs::create_dir_all(&locks).unwrap();
    assert_eq!(
        rc(&status(false)),
        0,
        "an empty, readable lockdir is an answer"
    );
    assert!(String::from_utf8_lossy(&status(false).stdout).contains("no claims"));

    fs::set_permissions(&locks, fs::Permissions::from_mode(0o000)).unwrap();
    // root reads everything, so there the case can't be made
    if fs::read_dir(&locks).is_err() {
        refused(&status(false), "unreadable");
        refused(&status(true), "unreadable, json");
    }
    fs::set_permissions(&locks, fs::Permissions::from_mode(0o755)).unwrap();
}

/// The same for a lockdir that exists but belongs to somebody else and is closed to us.
#[test]
fn status_of_another_users_closed_lockdir_is_undetermined() {
    let theirs = ["/var/root", "/root"].into_iter().find(
        |d| matches!(fs::read_dir(d), Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied),
    );
    let Some(dir) = theirs else {
        eprintln!("NOT RUN: no closed folder of another user here (running as root?)");
        return;
    };
    let o = Command::new(BIN)
        .arg("--status")
        .env("BENCH_LOCKDIR", dir)
        .output()
        .unwrap();
    let out = String::from_utf8_lossy(&o.stdout).to_string();
    assert_eq!(rc(&o), 4, "{dir}: {out}");
    assert!(
        out.contains("UNKNOWN") && !out.contains("no claims"),
        "{dir}: {out}"
    );
}
