//! Resolve native paths before projecting the complete snapshot into WASI.
use super::{Result, capture, cargo, checked, field};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs, io,
    path::{Path, PathBuf},
    process::Command,
};

fn guest_path(root: &Path, absolute: &Path) -> Result<String> {
    let relative = absolute
        .strip_prefix(root)
        .map_err(|_| format!("path outside checked repository: {}", absolute.display()))?;
    let mut guest = "/workspace".to_owned();
    for component in relative.components() {
        guest.push('/');
        guest.push_str(
            component
                .as_os_str()
                .to_str()
                .ok_or("Source path is not UTF-8")?,
        );
    }
    Ok(guest)
}

fn git_root(cwd: &Path) -> Result<Option<PathBuf>> {
    let output = capture(
        Command::new("git")
            .arg("-C")
            .arg(cwd)
            .args(["rev-parse", "--show-cdup"]),
        None,
    )?;
    if !output.status.success() {
        return Ok(None);
    }
    let relative = String::from_utf8(output.stdout)?;
    Ok(Some(cwd.join(relative.trim()).canonicalize()?))
}

fn gitlinks(root: Option<&Path>) -> Result<BTreeSet<PathBuf>> {
    let Some(root) = root else {
        return Ok(BTreeSet::new());
    };
    let output = checked(
        Command::new("git")
            .arg("-C")
            .arg(root)
            .args(["ls-files", "--stage", "-z"]),
        None,
    )?;
    output
        .split_terminator('\0')
        .filter(|record| record.starts_with("160000 "))
        .map(|record| {
            let (_, path) = record.split_once('\t').ok_or("Invalid Git index row")?;
            Ok(root.join(path))
        })
        .collect()
}

fn source_files(
    roots: Vec<PathBuf>,
    submodules: &BTreeSet<PathBuf>,
    root: &Path,
) -> Result<BTreeSet<String>> {
    let mut pending = roots;
    let mut seen = BTreeSet::new();
    let mut paths = BTreeSet::new();
    while let Some(directory) = pending.pop() {
        if submodules.contains(&directory) || !seen.insert(directory.clone()) {
            continue;
        }
        for item in fs::read_dir(directory)? {
            let item = item?;
            let path = item.path();
            let kind = item.file_type()?;
            if kind.is_dir() {
                if !matches!(
                    item.file_name().to_str(),
                    Some(".git" | ".venv" | "node_modules" | "target" | "vendor")
                ) && !submodules.contains(&path)
                {
                    pending.push(path);
                }
            } else if path.extension().is_some_and(|ext| ext == "rs")
                && (kind.is_file() || kind.is_symlink())
            {
                let canonical = path.canonicalize()?;
                if canonical.is_file() {
                    paths.insert(guest_path(root, &canonical)?);
                }
            }
        }
    }
    Ok(paths)
}

fn boundary(package: &Path, path: &str, root: &Path) -> Result<Value> {
    let relative = Path::new(path);
    if relative.is_absolute() {
        return Ok(json!({"absolute":true,"exists":false,"path":null}));
    }
    match package.join(relative).canonicalize() {
        Ok(canonical) => Ok(
            json!({"absolute":false,"exists":canonical.is_file(),"path":guest_path(root,&canonical).ok()}),
        ),
        Err(error)
            if matches!(
                error.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
            ) =>
        {
            Ok(json!({"absolute":false,"exists":false,"path":null}))
        }
        Err(error) => Err(error.into()),
    }
}

fn package(pkg: &Value, root: &Path) -> Result<(PathBuf, Value)> {
    let manifest = Path::new(field(pkg, "manifest_path")?).canonicalize()?;
    let package_root = manifest.parent().ok_or("Invalid manifest directory")?;
    let mut candidates = BTreeMap::new();
    if let Some(declared) = pkg["metadata"]["rust-skills2"]["generated-lint-boundaries"].as_array()
    {
        for relative in declared.iter().filter_map(Value::as_str) {
            candidates.insert(relative, boundary(package_root, relative, root)?);
        }
    }
    let mut targets = Vec::new();
    for target in pkg["targets"].as_array().ok_or("Missing Cargo targets")? {
        let canonical = Path::new(field(target, "src_path")?).canonicalize()?;
        if let Ok(path) = guest_path(root, &canonical) {
            targets.push(path);
        }
    }
    Ok((
        package_root.to_owned(),
        json!({
            "id":field(pkg,"id")?,"name":field(pkg,"name")?,"version":field(pkg,"version")?,
            "manifest":guest_path(root,&manifest)?,"metadata":pkg["metadata"],"targets":targets,"candidates":candidates
        }),
    ))
}

pub fn build(toolchain: &str, request: Option<&Value>) -> Result<(PathBuf, Value)> {
    let metadata: Value = serde_json::from_str(&checked(
        cargo(toolchain).args(["metadata", "--no-deps", "--format-version", "1"]),
        None,
    )?)?;
    let workspace = Path::new(field(&metadata, "workspace_root")?).canonicalize()?;
    let checkout = git_root(&workspace)?;
    let root = checkout.as_deref().unwrap_or(&workspace);
    let members = metadata["workspace_members"]
        .as_array()
        .ok_or("Missing Cargo members")?;
    let mut roots = Vec::new();
    let mut packages = Vec::new();
    for pkg in metadata["packages"]
        .as_array()
        .ok_or("Missing Cargo packages")?
        .iter()
        .filter(|p| members.contains(&p["id"]))
    {
        let (directory, snapshot) = package(pkg, root)?;
        roots.push(directory);
        packages.push(snapshot);
    }
    if packages.len() != members.len() || packages.is_empty() {
        return Err("Incomplete Cargo workspace inventory".into());
    }
    let configured: Value = serde_json::from_str(&checked(
        cargo(toolchain).args(["-Z", "unstable-options", "config", "get", "--format=json"]),
        None,
    )?)?;
    let rustflags: BTreeMap<_, _> = env::vars()
        .filter(|(name, _)| {
            matches!(
                name.as_str(),
                "RUSTFLAGS" | "CARGO_ENCODED_RUSTFLAGS" | "CARGO_BUILD_RUSTFLAGS"
            ) || (name.starts_with("CARGO_TARGET_") && name.ends_with("_RUSTFLAGS"))
        })
        .collect();
    let workspace_request = request.map(|value| {
        let mut result = value.clone();
        result["default_members"] = metadata["workspace_default_members"].clone();
        result["metadata"] = metadata["metadata"].clone();
        result
    });
    let paths = source_files(roots, &gitlinks(checkout.as_deref())?, root)?;
    let input = json!({
        "paths":paths,"clippy_help":checked(Command::new("clippy-driver").args([format!("+{toolchain}"),"-W".into(),"help".into()]),None)?,
        "workspace_manifest":guest_path(root,&workspace.join("Cargo.toml"))?,
        "packages":packages,"rustflags":rustflags,"cargo_config":configured,"workspace_request":workspace_request
    });
    Ok((root.to_owned(), input))
}
