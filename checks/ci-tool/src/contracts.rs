//! Native orchestration of the generated examples and their runtime contracts.
use super::{Result, invalid};
use serde::Deserialize;
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

#[derive(Deserialize)]
struct Example {
    expect: String,
    #[serde(default)]
    stable_run: bool,
    #[serde(default)]
    nightly_run: bool,
}

type Manifest = BTreeMap<String, Example>;

fn identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
}

fn run_command(command: &mut Command) -> Result<()> {
    let status = command.status()?;
    if !status.success() {
        return Err(invalid(format!("{command:?} failed: {status}")).into());
    }
    Ok(())
}

fn fixtures(root: &Path, manifest: &Manifest, target: &str, ci_tool: &Path) -> Result<()> {
    let names: BTreeSet<_> = manifest
        .values()
        .filter_map(|info| info.expect.strip_prefix("fixture:"))
        .collect();
    for name in &names {
        if !identifier(name) {
            return Err(invalid(format!("invalid fixture name: {name}")).into());
        }
        let verifier = root.join("checks/fixtures").join(name).join("verify.sh");
        if !verifier.is_file() {
            return Err(invalid(format!("fixture lacks verifier: {name}")).into());
        }
        println!("==> fixture contract: {name}");
        run_command(
            Command::new("bash")
                .arg(verifier)
                .arg(root)
                .arg(target)
                .arg(ci_tool)
                .current_dir(root),
        )?;
    }
    println!("OK: {} fixture contract(s)", names.len());
    Ok(())
}

#[derive(Deserialize)]
struct ArtifactTarget {
    name: String,
    kind: Vec<String>,
}

#[derive(Deserialize)]
struct CargoMessage {
    reason: String,
    target: Option<ArtifactTarget>,
    executable: Option<PathBuf>,
}

fn executables(stdout: &str, names: &BTreeSet<&str>) -> Result<BTreeMap<String, PathBuf>> {
    let mut result = BTreeMap::new();
    for line in stdout.lines().filter(|line| !line.trim().is_empty()) {
        let message: CargoMessage = serde_json::from_str(line)?;
        if message.reason == "compiler-artifact"
            && let (Some(target), Some(executable)) = (message.target, message.executable)
            && target.kind.iter().any(|kind| kind == "example")
            && let Some(previous) = result.insert(target.name, executable.clone())
            && previous != executable
        {
            return Err(invalid(
                "Cargo reported multiple distinct executable paths for one example",
            )
            .into());
        }
    }
    if result.len() != names.len() || names.iter().any(|name| !result.contains_key(*name)) {
        return Err(
            invalid("Cargo did not report an executable for every selected example").into(),
        );
    }
    Ok(result)
}

fn run_example(executable: &Path, directory: &Path, timeout: Duration) -> Result<()> {
    let mut child = Command::new(executable).current_dir(directory).spawn()?;
    let start = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            if status.success() {
                return Ok(());
            }
            return Err(invalid(format!("{} failed: {status}", executable.display())).into());
        }
        if start.elapsed() >= timeout {
            // Reap the terminated child before returning the failure.
            let kill = child.kill();
            let wait = child.wait();
            kill?;
            wait?;
            return Err(invalid(format!(
                "{} exceeded its runtime limit",
                executable.display()
            ))
            .into());
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn examples(root: &Path, manifest: &Manifest, target: &str, nightly: bool) -> Result<()> {
    let checks = root.join("checks");
    let directory = if nightly {
        checks.join("nightly")
    } else {
        checks
    };
    let selected: Vec<_> = manifest
        .iter()
        .filter(|(_, info)| {
            if nightly {
                info.expect == "nightly"
            } else {
                info.stable_run
            }
        })
        .collect();
    let mode = if nightly { "nightly" } else { "stable" };
    if selected.is_empty() || selected.iter().any(|(name, _)| !identifier(name)) {
        return Err(invalid(format!("invalid or empty {mode} example selection")).into());
    }
    let names: BTreeSet<_> = selected.iter().map(|(name, _)| name.as_str()).collect();
    let mut command = Command::new("cargo");
    command.current_dir(&directory).arg("build");
    if nightly {
        let mut generated = BTreeSet::new();
        for entry in fs::read_dir(directory.join("examples"))? {
            let path = entry?.path();
            if path.extension().is_some_and(|ext| ext == "rs") {
                generated.insert(
                    path.file_stem()
                        .and_then(|stem| stem.to_str())
                        .ok_or("Non-UTF8 example name")?
                        .to_owned(),
                );
            }
        }
        if generated
            .iter()
            .map(String::as_str)
            .collect::<BTreeSet<_>>()
            != names
        {
            return Err(invalid("nightly example inventory differs from generated sources").into());
        }
        command.args(["--examples", "--all-features"]);
    } else {
        for name in &names {
            command.args(["--example", name]);
        }
    }
    let output = command
        .args([
            "--target",
            target,
            "--locked",
            "--message-format=json-render-diagnostics",
        ])
        .stderr(Stdio::inherit())
        .output()?;
    if !output.status.success() {
        return Err(invalid(format!("Cargo {mode} examples failed: {}", output.status)).into());
    }
    let artifacts = executables(&String::from_utf8(output.stdout)?, &names)?;
    let mut ran = 0;
    for (name, info) in selected {
        if if nightly {
            info.nightly_run
        } else {
            info.stable_run
        } {
            let executable = artifacts.get(name).ok_or("Missing executable")?;
            run_example(executable, &directory, Duration::from_secs(30))?;
            ran += 1;
        }
    }
    println!(
        "OK: {} {mode} examples built; {ran} executable contracts passed",
        names.len()
    );
    Ok(())
}

struct CancellationFixture {
    file: PathBuf,
    created_directory: bool,
}

impl Drop for CancellationFixture {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.file);
        if self.created_directory
            && let Some(parent) = self.file.parent()
        {
            let _ = fs::remove_dir(parent);
        }
    }
}

fn cancellation(root: &Path, target: &str) -> Result<()> {
    let directory = root.join("checks/tests");
    let created_directory = !directory.exists();
    let name = "cancel_contract_generated";
    let file = directory.join(format!("{name}.rs"));
    if file.symlink_metadata().is_ok() {
        return Err(invalid("refusing to overwrite existing cancellation fixture").into());
    }
    super::cancellation::generate(root, &file)?;
    let _fixture = CancellationFixture {
        file,
        created_directory,
    };
    run_command(
        Command::new("cargo")
            .args(["test", "--locked", "--test", name, "--target", target])
            .current_dir(root.join("checks")),
    )
}

/// Run every generated runtime contract in the selected target configuration.
///
/// # Errors
/// Returns an error when the corpus, build, fixture, or executable fails.
pub fn run(root: &Path, target: &str, ci_tool: &Path) -> Result<()> {
    let root = root.canonicalize()?;
    let manifest = serde_json::from_slice(&fs::read(root.join("checks/manifest.json"))?)?;
    fixtures(&root, &manifest, target, ci_tool)?;
    examples(&root, &manifest, target, false)?;
    examples(&root, &manifest, target, true)?;
    cancellation(&root, target)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn exact_cargo_executable_inventory_is_required() -> Result<()> {
        let names = BTreeSet::from(["example"]);
        let ignored = json!({"reason":"compiler-artifact","target":{"name":"lib","kind":["lib"]},"executable":null});
        let artifact = json!({"reason":"compiler-artifact","target":{"name":"example","kind":["example"]},"executable":"/tmp/example"});
        let different = json!({"reason":"compiler-artifact","target":{"name":"example","kind":["example"]},"executable":"/tmp/other"});
        assert_eq!(
            executables(&format!("{ignored}\n{artifact}"), &names)?.get("example"),
            Some(&PathBuf::from("/tmp/example"))
        );
        assert!(executables(&ignored.to_string(), &names).is_err());
        assert!(executables(&format!("{artifact}\n{different}"), &names).is_err());
        assert!(executables(&artifact.to_string(), &BTreeSet::from(["different"])).is_err());
        Ok(())
    }

    #[cfg(unix)]
    #[test]
    fn process_failure_and_deadline_propagate() -> Result<()> {
        use std::os::unix::fs::PermissionsExt;
        struct Cleanup(PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let root =
            std::env::temp_dir().join(format!("rust-skills-contracts-{}", std::process::id()));
        fs::create_dir(&root)?;
        let _cleanup = Cleanup(root.clone());
        let script = root.join("fixture.sh");
        fs::write(&script, "#!/bin/sh\nexit 0\n")?;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o700))?;
        run_example(&script, &root, Duration::from_secs(2))?;
        fs::write(&script, "#!/bin/sh\nexit 7\n")?;
        assert!(run_example(&script, &root, Duration::from_secs(2)).is_err());
        fs::write(&script, "#!/bin/sh\nexec sleep 30\n")?;
        assert!(run_example(&script, &root, Duration::from_millis(100)).is_err());
        Ok(())
    }
}
