//! Native filesystem and Cargo transport for the isolated source-policy guest.
mod snapshot;
use serde_json::{Value, json};
use std::{
    env,
    error::Error,
    io::Write,
    path::{Path, PathBuf},
    process::{Command, ExitCode, Output, Stdio},
};
type Result<T> = std::result::Result<T, Box<dyn Error>>;

fn capture(command: &mut Command, input: Option<&[u8]>) -> Result<Output> {
    let mut child = command
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    // Drain both output streams while delivering potentially large snapshots.
    let output = std::thread::scope(|scope| -> Result<Output> {
        let writer = input.map(|bytes| {
            let stdin = child.stdin.take();
            scope.spawn(move || -> std::io::Result<()> {
                stdin
                    .ok_or_else(|| std::io::Error::other("missing child stdin"))?
                    .write_all(bytes)
            })
        });
        let result = child.wait_with_output()?;
        if let Some(writer) = writer {
            let written = writer.join().map_err(|_| "stdin writer panicked")?;
            if result.status.success() {
                written?;
            }
        }
        Ok(result)
    })?;
    Ok(output)
}

fn checked(command: &mut Command, input: Option<&[u8]>) -> Result<String> {
    let output = capture(command, input)?;
    if !output.stderr.is_empty() {
        eprint!("{}", String::from_utf8_lossy(&output.stderr));
    }
    if !output.status.success() {
        return Err(format!(
            "{command:?} failed ({}): {}",
            output.status,
            String::from_utf8_lossy(&output.stdout)
        )
        .into());
    }
    Ok(String::from_utf8(output.stdout)?)
}

fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str> {
    value[key]
        .as_str()
        .ok_or_else(|| format!("Missing string field {key}").into())
}

fn shell_path(path: &Path) -> String {
    let value = path.to_string_lossy().replace('\\', "/");
    value.strip_prefix("//?/").unwrap_or(&value).to_owned()
}

struct Guest {
    shell: PathBuf,
    runner: PathBuf,
    module: PathBuf,
}
impl Guest {
    fn invoke(&self, root: &Path, mode: &str, input: &Value) -> Result<Value> {
        let output = checked(
            Command::new(&self.shell).args([
                shell_path(&self.runner),
                shell_path(&self.module),
                shell_path(root),
                mode.to_owned(),
            ]),
            Some(&serde_json::to_vec(input)?),
        )?;
        Ok(serde_json::from_str(&output)?)
    }
}

fn cargo(toolchain: &str) -> Command {
    let mut command = Command::new("cargo");
    command.arg(format!("+{toolchain}"));
    command
}

fn check(guest: &Guest, toolchain: &str, rest: &[String]) -> Result<u8> {
    let request = match rest {
        [] => None,
        [default, selectors @ ..] if matches!(default.as_str(), "true" | "false") => {
            Some(json!({"default_allow_test_panics": default=="true", "cargo_args": selectors}))
        }
        _ => return Err("expected true|false followed by Cargo selectors".into()),
    };
    let (root, input) = snapshot::build(toolchain, request.as_ref())?;
    let report = guest.invoke(&root, "check", &input)?;
    let display =
        |message: &str| message.replace("/workspace/", &format!("{}/", shell_path(&root)));
    let violations = report["violations"]
        .as_array()
        .ok_or("Missing source policy violations")?;
    if !violations.is_empty() {
        eprintln!("rust-skills2: source lint suppression policy violations:");
        for violation in violations {
            eprintln!(
                "  - {}",
                display(violation.as_str().ok_or("Invalid violation")?)
            );
        }
        return Ok(1);
    }
    let summary = format!(
        "rust-skills2: source lint suppression policy OK ({} Rust files, {} generated lint boundaries, {} suppression attributes)",
        report["files"], report["boundaries"], report["suppression_attributes"],
    );
    if request.is_none() {
        println!("{summary}");
        return Ok(0);
    }
    eprintln!("{summary}");
    if let Some(error) = report["workspace_policy"]["Err"].as_str() {
        eprintln!("rust-skills2: {}", display(error));
        return Ok(2);
    }
    let rows = report["workspace_policy"]["Ok"]
        .as_array()
        .filter(|rows| !rows.is_empty())
        .ok_or("workspace policy did not return selected packages")?;
    let visibility = if report["explicit_visibility"] == true {
        "explicit"
    } else {
        "standard"
    };
    for row in rows {
        println!(
            "{}\t{}\t{visibility}",
            field(row, "policy")?,
            field(row, "spec")?
        );
    }
    Ok(0)
}

fn licenses(guest: &Guest, toolchain: &str, selectors: &[String]) -> Result<u8> {
    let root = env::current_dir()?.canonicalize()?;
    let plan = guest.invoke(&root, "license-selectors", &json!(selectors))?;
    let args: Vec<String> = serde_json::from_value(plan)?;
    let metadata: Value = serde_json::from_str(&checked(
        cargo(toolchain)
            .args(["metadata", "--no-deps", "--format-version", "1"])
            .args(
                args.iter()
                    .filter(|s| matches!(s.as_str(), "--locked" | "--offline" | "--frozen")),
            ),
        None,
    )?)?;
    let tree = checked(
        cargo(toolchain).arg("tree").args(&args).args([
            "--edges",
            "normal,no-proc-macro",
            "--prefix",
            "depth",
            "--format",
            "{p}\t{l}",
            "--color",
            "never",
        ]),
        None,
    )?;
    let report = guest.invoke(
        &root,
        "license-check",
        &json!({"metadata":metadata,"tree":tree}),
    )?;
    let entries = report.as_array().ok_or("Invalid license report")?;
    let mut failed = false;
    for entry in entries {
        let package = field(entry, "packageName")?;
        let license = field(entry, "license")?;
        let classification = field(entry, "classification")?;
        match classification {
            "strong" | "invalid-copyleft" => {
                eprintln!("GPL/AGPL release dependency: {package} — {license}");
                failed = true;
            }
            "weak" | "unknown" => eprintln!(
                "Release license review ({classification}): {package} — {}",
                if license.is_empty() {
                    "(undeclared)"
                } else {
                    license
                }
            ),
            "other" => (),
            _ => return Err("Invalid license classification".into()),
        }
    }
    println!(
        "Checked {} external normal dependency identities (excluding workspace members, build, dev and proc-macro edges).",
        entries.len()
    );
    Ok(u8::from(failed))
}

fn run() -> Result<u8> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [shell, runner, module, operation, toolchain, rest @ ..] = args.as_slice() else {
        return Err(
            "usage: source-policy-host SHELL RUNNER MODULE check|licenses NIGHTLY [ARGS...]".into(),
        );
    };
    if !regex::Regex::new(r"^nightly-\d{4}-\d{2}-\d{2}$")?.is_match(toolchain) {
        return Err("Expected dated nightly compiler".into());
    }
    let guest = Guest {
        shell: Path::new(shell).canonicalize()?,
        runner: Path::new(runner).canonicalize()?,
        module: Path::new(module).canonicalize()?,
    };
    match operation.as_str() {
        "check" => check(&guest, toolchain, rest),
        "licenses" => licenses(&guest, toolchain, rest),
        _ => Err("Unknown source-policy host operation".into()),
    }
}
fn main() -> ExitCode {
    match run() {
        Ok(status) => ExitCode::from(status),
        Err(error) => {
            eprintln!("rust-skills2: {error}");
            ExitCode::from(2)
        }
    }
}
