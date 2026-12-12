//! Release-only GPL-family checks. Evaluate SPDX grant alternatives and
//! obligations; do not pretend to certify all other licenses.
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{BTreeMap, BTreeSet},
    error::Error,
    io,
    sync::LazyLock,
};
type Result<T> = std::result::Result<T, Box<dyn Error>>;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug, Serialize)]
#[serde(rename_all = "kebab-case")]
enum Class {
    Other,
    Weak,
    Strong,
    Unknown,
    InvalidCopyleft,
}

static TOKENS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\(|\)|/|[A-Za-z0-9][A-Za-z0-9.\-+:]*")
        .unwrap_or_else(|e| unreachable!("static SPDX token pattern: {e}"))
});
static COPYLEFT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)\b(?:A|L)?GPL(?:-|\b)")
        .unwrap_or_else(|e| unreachable!("static SPDX family pattern: {e}"))
});
static EXCEPTION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^[A-Za-z0-9][A-Za-z0-9.\-+]*$")
        .unwrap_or_else(|e| unreachable!("static SPDX exception pattern: {e}"))
});

fn family(id: &str) -> Class {
    let lower = id.to_ascii_lowercase();
    let is_family = |prefix: &str| {
        lower == prefix
            || lower
                .strip_prefix(prefix)
                .is_some_and(|tail| tail.starts_with('-'))
    };
    if is_family("gpl") || is_family("agpl") {
        Class::Strong
    } else if is_family("lgpl") {
        Class::Weak
    } else if lower.starts_with("licenseref-")
        || lower.starts_with("documentref-")
        || matches!(lower.as_str(), "none" | "noassertion")
    {
        Class::Unknown
    } else {
        Class::Other
    }
}

struct Parser<'a> {
    tokens: &'a [&'a str],
    cursor: usize,
}
impl<'a> Parser<'a> {
    fn peek(&self) -> Option<&'a str> {
        self.tokens.get(self.cursor).copied()
    }
    fn take(&mut self) -> Option<&'a str> {
        let token = self.peek()?;
        self.cursor += 1;
        Some(token)
    }
    fn atom(&mut self, depth: usize) -> Option<Class> {
        // A manifest cannot exhaust the WASI stack with nested parentheses.
        if depth > 128 {
            return None;
        }
        let id = self.take()?;
        if id == "(" {
            let result = self.or(depth + 1)?;
            return (self.take() == Some(")")).then_some(result);
        }
        if matches!(id, "AND" | "OR" | "WITH" | ")" | "/") {
            return None;
        }
        let result = family(id);
        if self.peek() == Some("WITH") {
            self.take();
            let exception = self.take()?;
            if !EXCEPTION.is_match(exception) || matches!(exception, "AND" | "OR" | "WITH") {
                return None;
            }
        }
        Some(result)
    }
    fn and(&mut self, depth: usize) -> Option<Class> {
        let mut result = self.atom(depth)?;
        while self.peek() == Some("AND") {
            self.take();
            let right = self.atom(depth)?;
            result = if result == Class::Strong || right == Class::Strong {
                Class::Strong
            } else if result == Class::Weak || right == Class::Weak {
                Class::Weak
            } else {
                result.max(right)
            };
        }
        Some(result)
    }
    fn or(&mut self, depth: usize) -> Option<Class> {
        let mut result = self.and(depth)?;
        while matches!(self.peek(), Some("OR" | "/")) {
            self.take();
            result = result.min(self.and(depth)?);
        }
        Some(result)
    }
}
fn classify(expression: &str) -> Class {
    let invalid = || {
        if COPYLEFT.is_match(expression) {
            Class::InvalidCopyleft
        } else {
            Class::Unknown
        }
    };
    if expression.trim().is_empty() {
        return Class::Unknown;
    }
    let tokens: Vec<_> = TOKENS.find_iter(expression).map(|m| m.as_str()).collect();
    if tokens.concat()
        != expression
            .chars()
            .filter(|c| !c.is_whitespace())
            .collect::<String>()
    {
        return invalid();
    }
    let mut parser = Parser {
        tokens: &tokens,
        cursor: 0,
    };
    match parser.or(0) {
        Some(result) if parser.cursor == tokens.len() => result,
        _ => invalid(),
    }
}

fn selectors(args: &[String]) -> Result<Vec<String>> {
    let mut output = Vec::new();
    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        let flag = arg.as_str();
        let value = matches!(
            flag,
            "-p" | "--package" | "--exclude" | "-F" | "--features" | "--target"
        );
        let ignored_value = matches!(flag, "--bin" | "--example" | "--test" | "--bench");
        if value || ignored_value {
            let next = iter
                .next()
                .filter(|s| !s.is_empty() && !s.starts_with('-'))
                .ok_or_else(|| format!("missing value for {arg}"))?;
            if value {
                output.extend([arg.clone(), next.clone()]);
            }
        } else if matches!(
            flag,
            "--locked"
                | "--frozen"
                | "--offline"
                | "--workspace"
                | "--all-features"
                | "--no-default-features"
        ) {
            output.push(arg.clone());
        } else if matches!(
            flag,
            "--all-targets"
                | "--lib"
                | "--bins"
                | "--examples"
                | "--tests"
                | "--benches"
                | "--keep-going"
                | "--no-deps"
        ) {
            // Non-release Cargo selection flags are intentionally excluded.
        } else if let Some((key, value)) = flag.split_once('=') {
            if value.is_empty() {
                return Err(format!("missing value for {key}").into());
            }
            if matches!(key, "--package" | "--exclude" | "--features" | "--target") {
                output.push(arg.clone());
            } else if !matches!(key, "--bin" | "--example" | "--test" | "--bench") {
                return Err(format!("unsupported Cargo selector {arg}").into());
            }
        } else {
            return Err(format!("unsupported Cargo selector {arg}").into());
        }
    }
    Ok(output)
}

fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str> {
    value[key]
        .as_str()
        .ok_or_else(|| format!("Missing Cargo field {key}").into())
}
fn own(metadata: &Value) -> Result<BTreeSet<String>> {
    let members = metadata["workspace_members"]
        .as_array()
        .ok_or("Missing Cargo workspace members")?;
    let packages = metadata["packages"]
        .as_array()
        .ok_or("Missing Cargo workspace packages")?;
    let mut found = BTreeSet::new();
    let mut result = BTreeSet::new();
    for package in packages.iter().filter(|p| members.contains(&p["id"])) {
        if package["source"] != Value::Null || !found.insert(field(package, "id")?) {
            return Err("Invalid Cargo workspace member identities".into());
        }
        let manifest = field(package, "manifest_path")?;
        // Cargo's paths are host-native, even when interpreted by WASI.
        let directory = manifest
            .rsplit_once(['/', '\\'])
            .map(|(dir, _)| dir)
            .filter(|dir| !dir.is_empty())
            .ok_or("Missing Cargo manifest directory")?;
        result.insert(format!(
            "{} v{} ({directory})",
            field(package, "name")?,
            field(package, "version")?
        ));
    }
    if found.is_empty() || found.len() != members.len() {
        return Err("Incomplete Cargo workspace member identities".into());
    }
    Ok(result)
}
#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
struct Finding {
    package_name: String,
    license: String,
    classification: Class,
}
fn inspect(tree: &str, own: &BTreeSet<String>) -> Result<Vec<Finding>> {
    let row = Regex::new(r"^(\d+)([^\t]+)\t(.*)$")?;
    let mut findings = BTreeMap::new();
    for line in tree.lines().filter(|line| !line.trim().is_empty()) {
        let captures = row
            .captures(line)
            .ok_or_else(|| format!("unexpected cargo tree row: {line}"))?;
        let package = &captures[2];
        if captures[1].parse::<usize>()? == 0 || own.contains(package) {
            continue;
        }
        let license = captures[3]
            .strip_suffix(" (*)")
            .unwrap_or(&captures[3])
            .trim();
        findings
            .entry((package.to_owned(), license.to_owned()))
            .or_insert_with(|| Finding {
                package_name: package.to_owned(),
                license: license.to_owned(),
                classification: classify(license),
            });
    }
    Ok(findings.into_values().collect())
}
#[derive(Deserialize)]
struct Input {
    metadata: Value,
    tree: String,
}
pub fn run(mode: &str) -> Result<()> {
    match mode {
        "license-selectors" => {
            let args: Vec<String> = serde_json::from_reader(io::stdin().lock())?;
            serde_json::to_writer(io::stdout().lock(), &selectors(&args)?)?;
        }
        "license-check" => {
            let input: Input = serde_json::from_reader(io::stdin().lock())?;
            serde_json::to_writer(
                io::stdout().lock(),
                &inspect(&input.tree, &own(&input.metadata)?)?,
            )?;
        }
        _ => return Err("Unknown license mode".into()),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn exact_spdx_alternatives_and_obligations() {
        for (expression, expected) in [
            ("GPL-3.0+", Class::Strong),
            ("AGPL-3.0-only", Class::Strong),
            ("LGPL-3.0-only", Class::Weak),
            ("MIT OR GPL-3.0-only", Class::Other),
            ("GPL-2.0-only OR BSD-3-Clause", Class::Other),
            ("MIT/Apache-2.0/GPL-2.0", Class::Other),
            ("(MIT OR GPL-2.0-only) AND LGPL-3.0-only", Class::Weak),
            ("MIT AND (GPL-2.0-only OR AGPL-3.0-only)", Class::Strong),
            ("MIT OR GPL-2.0-only AND AGPL-3.0-only", Class::Other),
            ("GPL-2.0-only WITH Classpath-exception-2.0", Class::Strong),
            ("GPL-2.0-only AND LicenseRef-unknown", Class::Strong),
            ("GPL-2.0-only OR LicenseRef-unknown", Class::Strong),
            ("LGPL-3.0-only OR MIT", Class::Other),
            ("MIT AND LicenseRef-unknown", Class::Unknown),
            ("GPL-2.0-only OR (MIT", Class::InvalidCopyleft),
            ("", Class::Unknown),
            ("NOASSERTION", Class::Unknown),
        ] {
            assert_eq!(classify(expression), expected, "{expression}");
        }
    }
    #[test]
    fn exact_workspace_identity_and_selector_scope() -> Result<()> {
        let metadata = json!({"workspace_members":["path+file:///repo/linked#1.0.0"],"packages":[{"id":"path+file:///repo/linked#1.0.0","name":"linked","version":"1.0.0","source":null,"manifest_path":"/repo/linked/Cargo.toml"}]});
        let identities = own(&metadata)?;
        let graph = "0root v1.0.0 (/repo)\tGPL-2.0-only\n1linked v1.0.0 (/repo/linked)\tGPL-2.0-only\n2linked v1.0.0\tGPL-3.0-only\n2linked v1.0.0 (/external/linked)\tGPL-3.0-only\n1helper v1.0.0\tMIT\n1helper v1.0.0\tMIT (*)\n1unknown v1.0.0\t (*)";
        let findings = inspect(graph, &identities)?;
        assert_eq!(
            findings
                .iter()
                .map(|f| (f.package_name.as_str(), f.classification))
                .collect::<Vec<_>>(),
            [
                ("helper v1.0.0", Class::Other),
                ("linked v1.0.0", Class::Strong),
                ("linked v1.0.0 (/external/linked)", Class::Strong),
                ("unknown v1.0.0", Class::Unknown)
            ]
        );
        assert!(inspect("unrecognized", &identities).is_err());
        assert!(own(&json!({"workspace_members":["missing"],"packages":[]})).is_err());
        let parse = |args: &str| {
            selectors(
                &args
                    .split_whitespace()
                    .map(str::to_owned)
                    .collect::<Vec<_>>(),
            )
        };
        assert_eq!(
            parse(
                "--locked --workspace --all-targets --exclude foo -F gpu --target wasm32-wasip1 --test example"
            )?,
            [
                "--locked",
                "--workspace",
                "--exclude",
                "foo",
                "-F",
                "gpu",
                "--target",
                "wasm32-wasip1"
            ]
        );
        assert_eq!(
            parse("--offline --package=foo --no-default-features --features=bar --bin tool")?,
            [
                "--offline",
                "--package=foo",
                "--no-default-features",
                "--features=bar"
            ]
        );
        assert!(parse("--config hack").is_err());
        assert!(parse("--features --locked").is_err());
        Ok(())
    }
}
