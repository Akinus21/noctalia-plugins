//! displays-helper: niri output control companion for the Noctalia
//! akinus/displays plugin.
//!
//! Subcommands:
//!   outputs
//!       Print `niri msg -j outputs` verbatim (JSON) on stdout.
//!   apply <output> <action> [args...]
//!       Apply one output change live through `niri msg output ...`,
//!       then persist it into the niri config so it survives restart.
//!       <output> is the connector name (DP-6) or the stable EDID
//!       identity, the "Make Model Serial" string niri matches config
//!       blocks by; the live IPC call always uses the connector the
//!       identity currently resolves to. Actions: on, off,
//!       mode <MODE|auto>, custom-mode <MODE>, modeline <11 args>,
//!       scale <SCALE|auto>, transform <T>, position set <X> <Y>,
//!       position auto, vrr <on|off> [--on-demand]. Modeline is
//!       live-only: niri's config has no modeline key.
//!   ensure
//!       Persistence housekeeping, no live changes: create
//!       displays.kdl if missing, migrate any `output` blocks found
//!       in the main config into it, and make sure the main config
//!       includes it. Idempotent; prints "ok (repaired)" when it
//!       changed something. The engine service runs this at startup
//!       and periodically, because Niello's niello-init syncs the
//!       stock config.kdl over the user's at every login (and on a
//!       nightly timer), which deletes both appended blocks and the
//!       include line; displays.kdl is not synced, so the blocks
//!       survive there and only the include needs re-adding.
//!   canvas <socket> <state-file>
//!       Pixel-stream companion for the panel's Arrange view: serves
//!       frames rendered from the JSON state file on the given Unix
//!       socket until the shell disconnects for good. See canvas.rs.
//!
//! Persistence: blocks live in displays.kdl next to the main config,
//! keyed by the output's "Make Model Serial" identity (falling back
//! to the connector name when the monitor reports no EDID identity,
//! which is also how surface-display.kdl names eDP-1). The main
//! config includes displays.kdl, and niri's positional merging makes
//! the included blocks win over any duplicates elsewhere. A block
//! that already lives in another included file (e.g. the
//! provisioning-managed surface-display.kdl) is edited in place
//! rather than moved. The edited file is backed up first
//! (<file>.bak-<epoch>) and the whole config is checked with
//! `niri validate` afterwards; on failure the backup is restored.
//! For `position set`, the value persisted is the position niri
//! actually settled on, read back from `niri msg -j outputs` after
//! the live apply — niri repositions outputs to resolve overlaps, so
//! the requested position is not always the resulting one.
//!
//! Environment:
//!   DISPLAYS_NIRI_CONFIG  override the niri config path (tests)
//!   DISPLAYS_SKIP_LIVE    when "1", skip the live `niri msg output`
//!                         call and only persist (tests)
//!   DISPLAYS_OUTPUTS_JSON when non-empty, parse this as the
//!                         `niri msg -j outputs` result instead of
//!                         running niri (tests)
//!   DISPLAYS_SKIP_VALIDATE when "1", skip the `niri validate`
//!                         check after writes (tests)

mod canvas;

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{exit, Command};
use std::time::{SystemTime, UNIX_EPOCH};

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() {
        usage();
        exit(2);
    }
    match args[0].as_str() {
        "outputs" => cmd_outputs(),
        "ensure" => cmd_ensure(),
        "canvas" => {
            if args.len() != 3 {
                eprintln!("usage: displays-helper canvas <socket> <state-file>");
                exit(2);
            }
            exit(canvas::run(Path::new(&args[1]), Path::new(&args[2])));
        }
        "apply" => {
            if args.len() < 3 {
                eprintln!("usage: displays-helper apply <output> <action> [args...]");
                exit(2);
            }
            cmd_apply(&args[1], &args[2], &args[3..]);
        }
        "-h" | "--help" | "help" => usage(),
        other => {
            eprintln!("unknown subcommand: {other}");
            usage();
            exit(2);
        }
    }
}

fn usage() {
    eprintln!(
        "usage:\n  displays-helper outputs\n  displays-helper apply <output> <action> [args...]\n  displays-helper ensure\n  displays-helper canvas <socket> <state-file>\n\n<output> is a connector name or a \"Make Model Serial\" identity.\nactions: on | off | mode <MODE|auto> | custom-mode <MODE> |\n  modeline <11 args> | scale <SCALE|auto> | transform <T> |\n  position set <X> <Y> | position auto | vrr <on|off> [--on-demand]"
    );
}

// ---------------------------------------------------------------------------
// niri invocation
// ---------------------------------------------------------------------------

fn run_niri(argv: &[String]) -> Result<String, String> {
    let out = Command::new("niri")
        .args(argv)
        .output()
        .map_err(|e| format!("failed to run niri: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        Err(if stderr.is_empty() {
            format!("niri exited with {}", out.status)
        } else {
            stderr
        })
    }
}

fn cmd_outputs() {
    match run_niri(&["msg".into(), "-j".into(), "outputs".into()]) {
        Ok(s) => print!("{s}"),
        Err(e) => {
            eprintln!("{e}");
            exit(1);
        }
    }
}

/// Fetch and parse `niri msg -j outputs`.
fn outputs_json() -> Result<serde_json::Value, String> {
    if let Ok(injected) = env::var("DISPLAYS_OUTPUTS_JSON") {
        if !injected.is_empty() {
            return serde_json::from_str(&injected)
                .map_err(|e| format!("could not parse DISPLAYS_OUTPUTS_JSON: {e}"));
        }
    }
    let text = run_niri(&["msg".into(), "-j".into(), "outputs".into()])?;
    serde_json::from_str(&text).map_err(|e| format!("could not parse niri outputs JSON: {e}"))
}

/// The stable identity of one output: the "Make Model Serial" string
/// niri matches config blocks by, or "" when the monitor reports no
/// usable EDID identity (empty serial).
fn output_identity(out: &serde_json::Value) -> String {
    let get = |k: &str| out.get(k).and_then(|v| v.as_str()).unwrap_or("");
    if get("serial").trim().is_empty() {
        return String::new();
    }
    format!("{} {} {}", get("make"), get("model"), get("serial"))
        .trim()
        .to_string()
}

/// Resolve a user-supplied output reference — a connector name or a
/// "Make Model Serial" identity — to (connector, identity). The
/// identity falls back to the connector name when the output has no
/// EDID identity.
fn resolve_output(
    outputs: &serde_json::Value,
    ident: &str,
) -> Result<(String, String), String> {
    let obj = outputs
        .as_object()
        .ok_or_else(|| "niri outputs JSON is not an object".to_string())?;
    if let Some(out) = obj.get(ident) {
        let id = output_identity(out);
        return Ok((
            ident.to_string(),
            if id.is_empty() { ident.to_string() } else { id },
        ));
    }
    for (conn, out) in obj {
        if output_identity(out) == ident {
            return Ok((conn.clone(), ident.to_string()));
        }
    }
    Err(format!("output {ident} not found in `niri msg -j outputs`"))
}

// ---------------------------------------------------------------------------
// apply: live IPC + persistence
// ---------------------------------------------------------------------------

/// What one apply means for the config file: set `key` to a full line
/// (without indent), remove `key`, or no persistence at all.
enum Persist {
    Set(&'static str, String),
    Remove(&'static str),
    None,
}

fn cmd_apply(ident: &str, action: &str, rest: &[String]) {
    // Resolve the caller's reference (connector or stable identity)
    // first: the live IPC call needs the connector the output has
    // right now, persistence needs the identity.
    let outputs = match outputs_json() {
        Ok(o) => o,
        Err(e) => {
            eprintln!("{e}");
            exit(1);
        }
    };
    let (connector_owned, _identity) = match resolve_output(&outputs, ident) {
        Ok(r) => r,
        Err(e) => {
            eprintln!("{e}");
            exit(1);
        }
    };
    let connector: &str = &connector_owned;

    // Build the IPC argv and the persistence effect.
    let mut ipc: Vec<String> = vec!["msg".into(), "output".into(), connector.into()];
    let mut persist: Persist = match action {
        "on" => {
            ipc.push("on".into());
            Persist::Remove("off")
        }
        "off" => {
            ipc.push("off".into());
            Persist::Set("off", "off".into())
        }
        "mode" => {
            let mode = need(rest, 0, "mode <MODE|auto>");
            ipc.push("mode".into());
            ipc.push(mode.clone());
            if mode == "auto" {
                Persist::Remove("mode")
            } else {
                Persist::Set("mode", format!("mode \"{mode}\""))
            }
        }
        "custom-mode" => {
            let mode = need(rest, 0, "custom-mode <MODE>");
            ipc.push("custom-mode".into());
            ipc.push(mode.clone());
            // A custom mode persists as a plain mode string: niri's
            // config accepts any "WxH@refresh" there.
            Persist::Set("mode", format!("mode \"{mode}\""))
        }
        "modeline" => {
            if rest.len() != 11 {
                eprintln!("modeline needs 11 arguments, got {}", rest.len());
                exit(2);
            }
            ipc.push("modeline".into());
            ipc.extend(rest.iter().cloned());
            Persist::None // live-only: the config has no modeline key
        }
        "scale" => {
            let scale = need(rest, 0, "scale <SCALE|auto>");
            ipc.push("scale".into());
            ipc.push(scale.clone());
            if scale == "auto" {
                Persist::Remove("scale")
            } else {
                Persist::Set("scale", format!("scale {}", format_scale(&scale)))
            }
        }
        "transform" => {
            let t = need(rest, 0, "transform <T>");
            ipc.push("transform".into());
            ipc.push(t.clone());
            Persist::Set("transform", format!("transform \"{t}\""))
        }
        "position" => {
            let sub = need(rest, 0, "position set <X> <Y> | position auto");
            ipc.push("position".into());
            if sub == "auto" {
                ipc.push("auto".into());
                Persist::Remove("position")
            } else if sub == "set" {
                let x = need(rest, 1, "position set <X> <Y>");
                let y = need(rest, 2, "position set <X> <Y>");
                ipc.push("set".into());
                ipc.push(x.clone());
                ipc.push(y.clone());
                Persist::Set("position", format!("position x={x} y={y}"))
            } else {
                eprintln!("position: expected `set` or `auto`, got `{sub}`");
                exit(2);
            }
        }
        "vrr" => {
            let v = need(rest, 0, "vrr <on|off> [--on-demand]");
            let on_demand = rest.iter().any(|a| a == "--on-demand");
            ipc.push("vrr".into());
            ipc.push(v.clone());
            if on_demand {
                ipc.push("--on-demand".into());
            }
            match v.as_str() {
                "off" => Persist::Remove("variable-refresh-rate"),
                "on" => {
                    if on_demand {
                        Persist::Set(
                            "variable-refresh-rate",
                            "variable-refresh-rate on-demand=true".into(),
                        )
                    } else {
                        Persist::Set("variable-refresh-rate", "variable-refresh-rate".into())
                    }
                }
                _ => {
                    eprintln!("vrr: expected `on` or `off`, got `{v}`");
                    exit(2);
                }
            }
        }
        other => {
            eprintln!("unknown action: {other}");
            usage();
            exit(2);
        }
    };

    // 1. Live apply (unless the tests say to skip it).
    if env::var("DISPLAYS_SKIP_LIVE").ok().as_deref() != Some("1") {
        if let Err(e) = run_niri(&ipc) {
            eprintln!("live apply failed: {e}");
            exit(1);
        }
    }

    // For `position set`, persist the position niri actually settled
    // on, read back from a fresh outputs query: niri repositions
    // outputs to resolve overlaps, so the requested coordinates are
    // not always where the output ended up, and the config must
    // describe the layout the user is looking at. Falls back to the
    // requested values when the read-back is unavailable.
    if action == "position" && matches!(persist, Persist::Set("position", _)) {
        if let Ok(fresh) = outputs_json() {
            let logical = fresh
                .get(connector)
                .and_then(|o| o.get("logical"))
                .cloned();
            if let Some(l) = logical {
                let gx = l.get("x").and_then(|v| v.as_i64());
                let gy = l.get("y").and_then(|v| v.as_i64());
                if let (Some(x), Some(y)) = (gx, gy) {
                    persist = Persist::Set(
                        "position",
                        format!("position x={x} y={y}"),
                    );
                }
            }
        }
    }

    // 2. Persist.
    match persist {
        Persist::None => {
            println!("ok (live only, not persisted)");
        }
        p => {
            if let Err(e) = persist_change(ident, &p) {
                eprintln!("persist failed: {e}");
                exit(3);
            }
            println!("ok");
        }
    }
}

fn cmd_ensure() {
    match ensure_layout(&config_path()) {
        Ok(true) => println!("ok (repaired)"),
        Ok(false) => println!("ok"),
        Err(e) => {
            eprintln!("ensure failed: {e}");
            exit(3);
        }
    }
}

fn need(rest: &[String], idx: usize, what: &str) -> String {
    match rest.get(idx) {
        Some(v) => v.clone(),
        None => {
            eprintln!("missing argument: {what}");
            exit(2);
        }
    }
}

/// Format a scale factor for KDL: integers without a decimal point,
/// fractions trimmed of trailing zeros.
fn format_scale(s: &str) -> String {
    match s.parse::<f64>() {
        Ok(v) => {
            if v == v.trunc() {
                format!("{}", v as i64)
            } else {
                let t = format!("{v:.6}");
                t.trim_end_matches('0').trim_end_matches('.').to_string()
            }
        }
        Err(_) => s.to_string(),
    }
}

// ---------------------------------------------------------------------------
// Config persistence
// ---------------------------------------------------------------------------

fn config_path() -> PathBuf {
    if let Ok(p) = env::var("DISPLAYS_NIRI_CONFIG") {
        if !p.is_empty() {
            return PathBuf::from(p);
        }
    }
    if let Ok(x) = env::var("XDG_CONFIG_HOME") {
        if !x.is_empty() {
            return PathBuf::from(x).join("niri/config.kdl");
        }
    }
    let home = env::var("HOME").unwrap_or_else(|_| "/var/home/gabriel".into());
    PathBuf::from(home).join(".config/niri/config.kdl")
}

/// The main config plus every file it includes (in include order),
/// resolved relative to the main config's directory. Missing optional
/// includes are skipped.
fn config_files(main: &Path) -> Vec<PathBuf> {
    let mut files = vec![main.to_path_buf()];
    if let Ok(text) = fs::read_to_string(main) {
        let dir = main.parent().unwrap_or_else(|| Path::new(".")).to_path_buf();
        for line in text.lines() {
            if let Some(rel) = parse_include(line) {
                let p = dir.join(rel);
                if p.exists() && !files.contains(&p) {
                    files.push(p);
                }
            }
        }
    }
    files
}

/// Extract the path from an `include` line, e.g.
///   include "./noctalia.kdl"
///   include optional=true "./surface-display.kdl"
/// Returns None for non-include lines (comments included).
fn parse_include(line: &str) -> Option<String> {
    let t = line.trim_start();
    if !t.starts_with("include") {
        return None;
    }
    let rest = t.strip_prefix("include")?;
    if !rest.starts_with(|c: char| c.is_whitespace()) {
        return None;
    }
    // The path is the last quoted string on the line.
    let start = rest.rfind('"')?;
    let before = &rest[..start];
    let begin = before.rfind('"')? + 1;
    let path = &rest[begin..start];
    if path.is_empty() {
        None
    } else {
        Some(path.to_string())
    }
}

/// If `lines[i]` opens an `output "NAME" {` block, return NAME.
fn block_name_at(lines: &[String], i: usize) -> Option<String> {
    let line = &lines[i];
    let t = line.trim_start();
    if !t.starts_with("output") {
        return None;
    }
    let after = &t["output".len()..];
    if !after.starts_with(|c: char| c.is_whitespace()) {
        return None;
    }
    if !line.contains('{') {
        return None;
    }
    // Extract the first quoted string as the block name.
    let q1 = after.find('"')?;
    let q2 = after[q1 + 1..].find('"')? + q1 + 1;
    Some(after[q1 + 1..q2].to_string())
}

/// Given a block opening at line `start`, find the line of its
/// matching closing brace.
fn block_end(lines: &[String], start: usize) -> Option<usize> {
    let mut depth = 0i32;
    for (j, l) in lines.iter().enumerate().skip(start) {
        for c in l.chars() {
            match c {
                '{' => depth += 1,
                '}' => depth -= 1,
                _ => {}
            }
        }
        if depth == 0 {
            return Some(j);
        }
    }
    None
}

/// Locate the `output "NAME" { ... }` block whose NAME is one of
/// `names`. Returns (start_line, end_line) inclusive indices into
/// `lines`, where end_line is the closing brace line.
fn find_block(lines: &[String], names: &[String]) -> Option<(usize, usize)> {
    for i in 0..lines.len() {
        if let Some(name) = block_name_at(lines, i) {
            if names.iter().any(|n| n == &name) {
                return block_end(lines, i).map(|e| (i, e));
            }
        }
    }
    None
}

/// Every top-level `output` block in the file: (name, start, end).
fn find_all_blocks(lines: &[String]) -> Vec<(String, usize, usize)> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < lines.len() {
        if let Some(name) = block_name_at(lines, i) {
            if let Some(e) = block_end(lines, i) {
                out.push((name, i, e));
                i = e + 1;
                continue;
            }
        }
        i += 1;
    }
    out
}

/// The first whitespace/`=` separated token of a line: the KDL key.
fn line_key(line: &str) -> &str {
    let t = line.trim_start();
    let end = t
        .find(|c: char| c.is_whitespace() || c == '=')
        .unwrap_or(t.len());
    &t[..end]
}

fn line_indent(line: &str) -> String {
    let n = line.len() - line.trim_start().len();
    line[..n].to_string()
}

/// Apply one key change inside the block at (start, end): replace the
/// existing key line, insert before the closing brace, or remove the
/// key line. `value == None` removes.
fn edit_block(lines: &mut Vec<String>, start: usize, end: usize, key: &str, value: Option<&str>) {
    for i in (start + 1)..end {
        if line_key(&lines[i]) == key {
            match value {
                Some(v) => {
                    let indent = line_indent(&lines[i]);
                    lines[i] = format!("{indent}{v}");
                }
                None => {
                    lines.remove(i);
                }
            }
            return;
        }
    }
    if let Some(v) = value {
        lines.insert(end, format!("    {v}"));
    }
}

/// The plugin-owned persistence file, next to the main config. It is
/// not one of the files Niello's provisioning syncs, so blocks stored
/// here survive the sync that restores the stock config.kdl.
fn displays_path(main: &Path) -> PathBuf {
    main.with_file_name("displays.kdl")
}

const DISPLAYS_INCLUDE: &str = "./displays.kdl";
const DISPLAYS_HEADER: &str =
    "// akinus/displays (Noctalia plugin): persisted output blocks,\n\
     // keyed by each monitor's \"Make Model Serial\" identity so they\n\
     // survive connector renames and the Niello config sync.\n";

fn read_lines(path: &Path) -> Result<Vec<String>, String> {
    let text = fs::read_to_string(path)
        .map_err(|e| format!("could not read {}: {e}", path.display()))?;
    Ok(text.lines().map(|s| s.to_string()).collect())
}

fn join_lines(lines: &[String]) -> String {
    let mut content = lines.join("\n");
    content.push('\n');
    content
}

fn epoch() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Copy `path` to `<path>.bak-<epoch>` and return the backup path.
fn backup_file(path: &Path) -> Result<PathBuf, String> {
    let backup = path.with_extension(format!("kdl.bak-{}", epoch()));
    fs::copy(path, &backup).map_err(|e| format!("backup failed: {e}"))?;
    Ok(backup)
}

/// Run `niri validate` against the main config. Skipped when
/// DISPLAYS_SKIP_VALIDATE=1 (tests, where niri may not exist).
fn validate_config(main: &Path) -> Result<(), String> {
    if env::var("DISPLAYS_SKIP_VALIDATE").ok().as_deref() == Some("1") {
        return Ok(());
    }
    let check = Command::new("niri")
        .args(["validate", "-c"])
        .arg(main)
        .output();
    match check {
        Ok(out) if out.status.success() => Ok(()),
        Ok(out) => Err(format!(
            "niri validate failed: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        )),
        Err(e) => Err(format!("could not run niri validate: {e}")),
    }
}

/// Back up `path`, write `content`, validate the whole config via
/// `main`; restore the backup on any failure.
fn write_checked(path: &Path, content: &str, main: &Path) -> Result<(), String> {
    let backup = if path.exists() {
        Some(backup_file(path)?)
    } else {
        None
    };
    if let Err(e) = fs::write(path, content) {
        return Err(format!("write failed: {e}"));
    }
    if let Err(e) = validate_config(main) {
        match &backup {
            Some(b) => {
                let _ = fs::copy(b, path);
            }
            None => {
                let _ = fs::remove_file(path);
            }
        }
        return Err(format!("{e}; {} restored", path.display()));
    }
    Ok(())
}

/// Persistence housekeeping (see the `ensure` subcommand): make sure
/// displays.kdl exists, move any `output` blocks out of the main
/// config into it, and make sure the main config includes it.
/// Returns true when anything changed. Only the main config is
/// migrated out of: included files such as surface-display.kdl are
/// provisioning-managed on purpose and keep their blocks.
fn ensure_layout(main: &Path) -> Result<bool, String> {
    if !main.exists() {
        return Err(format!("niri config not found at {}", main.display()));
    }
    let displays = displays_path(main);
    let mut changed = false;

    let mut main_lines = read_lines(main)?;
    let mut disp_lines: Vec<String> = if displays.exists() {
        read_lines(&displays)?
    } else {
        changed = true;
        DISPLAYS_HEADER.lines().map(|s| s.to_string()).collect()
    };

    // Migrate blocks out of the main config. Iterate from the last
    // block to the first so earlier indices stay valid while removing.
    let blocks = find_all_blocks(&main_lines);
    if !blocks.is_empty() {
        changed = true;
        let have: Vec<String> = find_all_blocks(&disp_lines)
            .into_iter()
            .map(|(n, _, _)| n)
            .collect();
        let mut moved: Vec<Vec<String>> = Vec::new();
        for (name, s, e) in blocks.iter().rev() {
            let mut chunk: Vec<String> = main_lines.drain(*s..=*e).collect();
            // Drop the plugin comment line that may precede the block.
            if *s > 0 && main_lines.get(*s - 1).map(|l| l.contains("akinus/displays")) == Some(true) {
                main_lines.remove(*s - 1);
            }
            // A trailing blank separator goes with the block.
            if chunk.last().map(|l| !l.is_empty()).unwrap_or(false) {
                chunk.push(String::new());
            }
            if !have.contains(name) {
                moved.push(chunk);
            }
        }
        for chunk in moved.into_iter().rev() {
            if disp_lines.last().map(|l| !l.is_empty()).unwrap_or(false) {
                disp_lines.push(String::new());
            }
            disp_lines.extend(chunk);
        }
    }

    // Make sure the main config includes displays.kdl.
    let has_include = main_lines
        .iter()
        .filter_map(|l| parse_include(l))
        .any(|p| p == DISPLAYS_INCLUDE || p == "displays.kdl");
    if !has_include {
        changed = true;
        if main_lines.last().map(|l| !l.is_empty()).unwrap_or(false) {
            main_lines.push(String::new());
        }
        main_lines.push(format!("include optional=true \"{DISPLAYS_INCLUDE}\""));
    }

    if !changed {
        return Ok(false);
    }

    // Back up both files, write both, validate once; restore both on
    // failure so a bad pass cannot leave a half-migrated layout.
    let main_backup = backup_file(main)?;
    let disp_backup = if displays.exists() {
        Some(backup_file(&displays)?)
    } else {
        None
    };
    let result = (|| -> Result<(), String> {
        fs::write(&displays, join_lines(&disp_lines))
            .map_err(|e| format!("write failed: {e}"))?;
        fs::write(main, join_lines(&main_lines))
            .map_err(|e| format!("write failed: {e}"))?;
        validate_config(main)
    })();
    if let Err(e) = result {
        let _ = fs::copy(&main_backup, main);
        match &disp_backup {
            Some(b) => {
                let _ = fs::copy(b, &displays);
            }
            None => {
                let _ = fs::remove_file(&displays);
            }
        }
        return Err(format!("{e}; config restored from backup"));
    }
    Ok(true)
}

fn persist_change(ident: &str, persist: &Persist) -> Result<(), String> {
    let (key, value): (&str, Option<String>) = match persist {
        Persist::Set(k, v) => (*k, Some(v.clone())),
        Persist::Remove(k) => (*k, None),
        Persist::None => return Ok(()),
    };

    let main = config_path();
    if !main.exists() {
        return Err(format!("niri config not found at {}", main.display()));
    }
    // Blocks live in displays.kdl now; make sure the layout is in
    // place (this also migrates a block we are about to edit out of
    // the main config).
    ensure_layout(&main)?;

    // Identify the output: accept the connector name or the stable
    // identity, search blocks by both.
    let outputs = outputs_json()?;
    let (connector, identity) = resolve_output(&outputs, ident)?;
    let mut names = vec![identity.clone()];
    if connector != identity {
        names.push(connector.clone());
    }

    let displays = displays_path(&main);

    // Search displays.kdl first: it is the authoritative home. Fall
    // back to the config files (the main config and its includes,
    // last match in include order wins) for blocks that live in
    // provisioning-managed files and must be edited in place.
    let mut target: Option<(PathBuf, Vec<String>, (usize, usize))> = None;
    if displays.exists() {
        let lines = read_lines(&displays)?;
        if let Some(range) = find_block(&lines, &names) {
            target = Some((displays.clone(), lines, range));
        }
    }
    if target.is_none() {
        for f in config_files(&main) {
            if f == displays {
                continue;
            }
            let lines = read_lines(&f)?;
            if let Some(range) = find_block(&lines, &names) {
                target = Some((f.clone(), lines, range));
            }
        }
    }

    let (path, mut lines, (start, end)) = match target {
        Some(t) => t,
        None => {
            // No block anywhere: create one in displays.kdl, keyed by
            // the stable identity.
            let mut lines = read_lines(&displays)?;
            if lines.last().map(|l| !l.is_empty()).unwrap_or(false) {
                lines.push(String::new());
            }
            lines.push("// Added by akinus/displays (Noctalia plugin).".into());
            lines.push(format!("output \"{identity}\" {{"));
            let start = lines.len() - 1;
            lines.push("}".into());
            let end = lines.len() - 1;
            (displays.clone(), lines, (start, end))
        }
    };

    edit_block(&mut lines, start, end, key, value.as_deref());
    write_checked(&path, &join_lines(&lines), &main)
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    fn lines(s: &str) -> Vec<String> {
        s.lines().map(|x| x.to_string()).collect()
    }

    #[test]
    fn include_parsing() {
        assert_eq!(
            parse_include("include \"./noctalia.kdl\""),
            Some("./noctalia.kdl".into())
        );
        assert_eq!(
            parse_include("include optional=true \"./surface-display.kdl\""),
            Some("./surface-display.kdl".into())
        );
        assert_eq!(parse_include("// include \"./x.kdl\""), None);
        assert_eq!(parse_include("layout {"), None);
    }

    #[test]
    fn block_finding_and_editing() {
        let text = "output \"BenQ GW2480 HAL01\" {\n    mode \"1920x1080@60.000\"\n    scale 1\n}\n\noutput \"eDP-1\" {\n    off\n}\n";
        let mut ls = lines(text);
        let names = vec!["DP-5".to_string(), "BenQ GW2480 HAL01".to_string()];
        let (s, e) = find_block(&ls, &names).expect("block");
        assert_eq!((s, e), (0, 3));
        edit_block(&mut ls, s, e, "scale", Some("scale 1.5"));
        assert_eq!(ls[2], "    scale 1.5");
        edit_block(&mut ls, s, e, "position", Some("position x=0 y=0"));
        assert_eq!(ls[3], "    position x=0 y=0");
        edit_block(&mut ls, s, e, "mode", None);
        assert!(ls.iter().all(|l| line_key(l) != "mode"));
    }

    #[test]
    fn block_by_connector_name() {
        let text = "output \"eDP-1\" {\n    scale 2\n}\n";
        let ls = lines(text);
        let names = vec!["eDP-1".to_string(), "LG Display 0x0719 0x2303".to_string()];
        assert_eq!(find_block(&ls, &names), Some((0, 2)));
    }

    #[test]
    fn scale_formatting() {
        assert_eq!(format_scale("2"), "2");
        assert_eq!(format_scale("2.0"), "2");
        assert_eq!(format_scale("1.25"), "1.25");
        assert_eq!(format_scale("1.5"), "1.5");
    }

    fn sample_outputs() -> serde_json::Value {
        serde_json::json!({
            "DP-6": { "make": "PNP(BNQ)", "model": "BenQ GW2480", "serial": "HAL0501401Q" },
            "DP-9": { "make": "PNP(BNQ)", "model": "BenQ GW2480", "serial": "HAL0552301Q" },
            "HDMI-A-1": { "make": "Unknown", "model": "Projector", "serial": "" }
        })
    }

    #[test]
    fn identity_resolution() {
        let outs = sample_outputs();
        // By connector.
        let (conn, id) = resolve_output(&outs, "DP-9").expect("by connector");
        assert_eq!(conn, "DP-9");
        assert_eq!(id, "PNP(BNQ) BenQ GW2480 HAL0552301Q");
        // By identity — the connector it currently resolves to.
        let (conn, id) =
            resolve_output(&outs, "PNP(BNQ) BenQ GW2480 HAL0501401Q").expect("by identity");
        assert_eq!(conn, "DP-6");
        assert_eq!(id, "PNP(BNQ) BenQ GW2480 HAL0501401Q");
        // No EDID serial: identity falls back to the connector name.
        let (conn, id) = resolve_output(&outs, "HDMI-A-1").expect("fallback");
        assert_eq!(conn, "HDMI-A-1");
        assert_eq!(id, "HDMI-A-1");
        // Unknown output errors.
        assert!(resolve_output(&outs, "DP-42").is_err());
    }

    #[test]
    fn all_blocks_enumeration() {
        let text = "/-output \"eDP-1\" {\n}\n\noutput \"A\" {\n    scale 1\n}\n\noutput \"B\" {\n}\n";
        let ls = lines(text);
        let blocks = find_all_blocks(&ls);
        assert_eq!(blocks.len(), 2);
        assert_eq!(blocks[0].0, "A");
        assert_eq!(blocks[1].0, "B");
    }

    #[test]
    fn ensure_migrates_and_includes() {
        std::env::set_var("DISPLAYS_SKIP_VALIDATE", "1");
        let dir = std::env::temp_dir().join(format!("displays-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).expect("mkdir");
        let main = dir.join("config.kdl");
        fs::write(
            &main,
            "input {\n}\n\n// Added by akinus/displays (Noctalia plugin).\noutput \"PNP(BNQ) BenQ GW2480 HAL0552301Q\" {\n    transform \"normal\"\n    position x=2144 y=776\n}\n",
        )
        .expect("write config");

        assert!(ensure_layout(&main).expect("first ensure"));
        let disp = fs::read_to_string(dir.join("displays.kdl")).expect("displays.kdl");
        assert!(disp.contains("HAL0552301Q"), "block migrated: {disp}");
        assert!(disp.contains("position x=2144 y=776"), "values kept: {disp}");
        let cfg = fs::read_to_string(&main).expect("config");
        assert!(!cfg.contains("HAL0552301Q"), "block left config: {cfg}");
        assert!(cfg.contains("include optional=true \"./displays.kdl\""), "include added: {cfg}");

        // Idempotent: a second pass changes nothing.
        assert!(!ensure_layout(&main).expect("second ensure"));
        let _ = fs::remove_dir_all(&dir);
    }
}
