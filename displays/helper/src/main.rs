//! displays-helper: niri output control companion for the Noctalia
//! akinus/displays plugin.
//!
//! Subcommands:
//!   outputs
//!       Print `niri msg -j outputs` verbatim (JSON) on stdout.
//!   apply <connector> <action> [args...]
//!       Apply one output change live through `niri msg output ...`,
//!       then persist it into the niri config so it survives restart.
//!       Actions: on, off, mode <MODE|auto>, custom-mode <MODE>,
//!       modeline <11 args>, scale <SCALE|auto>, transform <T>,
//!       position set <X> <Y>, position auto, vrr <on|off> [--on-demand].
//!       Modeline is live-only: niri's config has no modeline key.
//!   canvas <socket> <state-file>
//!       Pixel-stream companion for the panel's Arrange view: serves
//!       frames rendered from the JSON state file on the given Unix
//!       socket until the shell disconnects for good. See canvas.rs.
//!
//! Persistence: the output's block is matched by its
//! "Make Model Serial" string (falling back to the connector name,
//! which is how niri matches blocks and how surface-display.kdl
//! names eDP-1). Included files are searched too; when several files
//! hold a block for the output, the last one in include order wins,
//! mirroring niri's positional merging. A new block is appended to
//! the main config. The edited file is backed up first
//! (<file>.bak-<epoch>) and the whole config is checked with
//! `niri validate` afterwards; on failure the backup is restored.
//!
//! Environment:
//!   DISPLAYS_NIRI_CONFIG  override the niri config path (tests)
//!   DISPLAYS_SKIP_LIVE    when "1", skip the live `niri msg output`
//!                         call and only persist (tests)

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
        "canvas" => {
            if args.len() != 3 {
                eprintln!("usage: displays-helper canvas <socket> <state-file>");
                exit(2);
            }
            exit(canvas::run(Path::new(&args[1]), Path::new(&args[2])));
        }
        "apply" => {
            if args.len() < 3 {
                eprintln!("usage: displays-helper apply <connector> <action> [args...]");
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
        "usage:\n  displays-helper outputs\n  displays-helper apply <connector> <action> [args...]\n  displays-helper canvas <socket> <state-file>\n\nactions: on | off | mode <MODE|auto> | custom-mode <MODE> |\n  modeline <11 args> | scale <SCALE|auto> | transform <T> |\n  position set <X> <Y> | position auto | vrr <on|off> [--on-demand]"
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
    let text = run_niri(&["msg".into(), "-j".into(), "outputs".into()])?;
    serde_json::from_str(&text).map_err(|e| format!("could not parse niri outputs JSON: {e}"))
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

fn cmd_apply(connector: &str, action: &str, rest: &[String]) {
    // Build the IPC argv and the persistence effect.
    let mut ipc: Vec<String> = vec!["msg".into(), "output".into(), connector.into()];
    let persist: Persist = match action {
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

    // 2. Persist.
    match persist {
        Persist::None => {
            println!("ok (live only, not persisted)");
        }
        p => {
            if let Err(e) = persist_change(connector, &p) {
                eprintln!("persist failed: {e}");
                exit(3);
            }
            println!("ok");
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

/// Locate the `output "NAME" { ... }` block whose NAME is one of
/// `names`. Returns (start_line, end_line) inclusive indices into
/// `lines`, where end_line is the closing brace line.
fn find_block(lines: &[String], names: &[String]) -> Option<(usize, usize)> {
    for (i, line) in lines.iter().enumerate() {
        let t = line.trim_start();
        if !t.starts_with("output") {
            continue;
        }
        let after = &t["output".len()..];
        if !after.starts_with(|c: char| c.is_whitespace()) {
            continue;
        }
        // Extract the first quoted string as the block name.
        let q1 = after.find('"')?;
        let q2 = after[q1 + 1..].find('"')? + q1 + 1;
        let name = &after[q1 + 1..q2];
        if !names.iter().any(|n| n == name) {
            continue;
        }
        if !line.contains('{') {
            continue;
        }
        // Track brace depth to the matching close.
        let mut depth = 0i32;
        for (j, l) in lines.iter().enumerate().skip(i) {
            for c in l.chars() {
                match c {
                    '{' => depth += 1,
                    '}' => depth -= 1,
                    _ => {}
                }
            }
            if depth == 0 {
                return Some((i, j));
            }
        }
        return None;
    }
    None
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

fn persist_change(connector: &str, persist: &Persist) -> Result<(), String> {
    let (key, value): (&str, Option<String>) = match persist {
        Persist::Set(k, v) => (*k, Some(v.clone())),
        Persist::Remove(k) => (*k, None),
        Persist::None => return Ok(()),
    };

    // Identify the output: niri matches blocks by connector name or by
    // the "Make Model Serial" string; accept both when searching.
    let outputs = outputs_json()?;
    let out = outputs
        .get(connector)
        .ok_or_else(|| format!("output {connector} not found in `niri msg -j outputs`"))?;
    let get = |k: &str| out.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let serial_name = format!("{} {} {}", get("make"), get("model"), get("serial"))
        .trim()
        .to_string();
    let mut names = vec![connector.to_string()];
    if !serial_name.is_empty() && serial_name != connector {
        names.push(serial_name.clone());
    }

    let main = config_path();
    if !main.exists() {
        return Err(format!("niri config not found at {}", main.display()));
    }
    let files = config_files(&main);

    // Search every file; the last match in include order wins.
    let mut target: Option<(PathBuf, Vec<String>, (usize, usize))> = None;
    for f in &files {
        let text = fs::read_to_string(f)
            .map_err(|e| format!("could not read {}: {e}", f.display()))?;
        let lines: Vec<String> = text.lines().map(|s| s.to_string()).collect();
        if let Some(range) = find_block(&lines, &names) {
            target = Some((f.clone(), lines, range));
        }
    }

    let (path, mut lines, (start, end)) = match target {
        Some(t) => t,
        None => {
            // No block anywhere: append a new one to the main config.
            let text = fs::read_to_string(&main)
                .map_err(|e| format!("could not read {}: {e}", main.display()))?;
            let mut lines: Vec<String> = text.lines().map(|s| s.to_string()).collect();
            if lines.last().map(|l| !l.is_empty()).unwrap_or(false) {
                lines.push(String::new());
            }
            lines.push("// Added by akinus/displays (Noctalia plugin).".into());
            lines.push(format!("output \"{serial_name}\" {{"));
            let start = lines.len() - 1;
            lines.push("}".into());
            let end = lines.len() - 1;
            (main.clone(), lines, (start, end))
        }
    };

    edit_block(&mut lines, start, end, key, value.as_deref());

    // Back up the file we are about to change, then write.
    let epoch = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let backup = path.with_extension(format!("kdl.bak-{epoch}"));
    fs::copy(&path, &backup).map_err(|e| format!("backup failed: {e}"))?;
    let mut content = lines.join("\n");
    content.push('\n');
    fs::write(&path, &content).map_err(|e| format!("write failed: {e}"))?;

    // Validate the whole config; restore the backup on failure.
    let check = Command::new("niri")
        .args(["validate", "-c"])
        .arg(&main)
        .output();
    match check {
        Ok(out) if out.status.success() => Ok(()),
        Ok(out) => {
            let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let _ = fs::copy(&backup, &path);
            Err(format!(
                "niri validate failed, config restored from backup: {stderr}"
            ))
        }
        Err(e) => {
            let _ = fs::copy(&backup, &path);
            Err(format!("could not run niri validate, config restored: {e}"))
        }
    }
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
}
