//! Diagnose native playback tools only after playback preparation fails.

use std::path::Path;
use std::process::Stdio;
use std::time::Duration;

use tokio::io::AsyncReadExt;

#[derive(Debug, serde::Serialize)]
pub struct SetupError {
    pub tool: &'static str,
    pub message: String,
    pub command: String,
}

#[derive(Clone, Copy)]
pub(crate) enum Tool {
    Mpv,
    YtDlp,
    Deno,
}

impl Tool {
    fn name(self) -> &'static str {
        match self {
            Self::Mpv => "mpv",
            Self::YtDlp => "yt-dlp",
            Self::Deno => "deno",
        }
    }

    pub(crate) async fn problem(self) -> Option<SetupError> {
        let path = super::tool(self.name());
        self.check(&path, Duration::from_secs(3)).await.err()
    }

    async fn check(self, path: &Path, deadline: Duration) -> Result<(), SetupError> {
        let name = self.name();
        let problem = |action, reason: &str| SetupError {
            tool: name,
            message: format!("{name} ({}): {reason}", path.display()),
            command: format!("brew {action} {name}"),
        };
        let mut child = tokio::process::Command::new(path)
            .arg("--version")
            .env("PATH", super::tool_path())
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .map_err(|error| {
                if error.kind() == std::io::ErrorKind::NotFound && !path.is_absolute() {
                    problem("install", "executable not found.")
                } else {
                    problem("reinstall", "could not launch.")
                }
            })?;
        let output = tokio::time::timeout(deadline, async {
            let mut output = Vec::new();
            child
                .stdout
                .take()?
                .take(8193)
                .read_to_end(&mut output)
                .await
                .ok()?;
            if output.len() > 8192 || !child.wait().await.ok()?.success() {
                return None;
            }
            Some(output)
        })
        .await
        .map_err(|_| problem("reinstall", "version check timed out."))?
        .ok_or_else(|| problem("reinstall", "version check failed."))?;
        let invalid = || problem("reinstall", "could not read its version.");
        let line = std::str::from_utf8(&output)
            .ok()
            .and_then(|s| s.lines().next())
            .ok_or_else(invalid)?;
        let version = match self {
            Self::Mpv | Self::Deno => line
                .strip_prefix(name)
                .and_then(|rest| rest.strip_prefix(' ')),
            Self::YtDlp => Some(line),
        }
        .and_then(|s| s.split_whitespace().next())
        .ok_or_else(invalid)?;
        let core = version
            .trim_start_matches('v')
            .split(['-', '+'])
            .next()
            .unwrap_or_default();
        let mut digits = core.split('.').map(str::parse::<u32>);
        let major = digits.next().and_then(Result::ok).ok_or_else(invalid)?;
        let minor = digits.next().and_then(Result::ok).ok_or_else(invalid)?;
        let patch = digits.next().and_then(Result::ok).ok_or_else(invalid)?;
        let minimum = match self {
            Self::Mpv if (major, minor) < (0, 41) => "0.41",
            Self::Deno if (major, minor) < (2, 3) => "2.3.0",
            Self::YtDlp
                if !(2000..=9999).contains(&major)
                    || !(1..=12).contains(&minor)
                    || !(1..=31).contains(&patch) =>
            {
                return Err(invalid());
            }
            _ => return Ok(()),
        };
        Err(problem(
            "upgrade",
            &format!("version {core} requires an update to {minimum} or later."),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[tokio::test]
    async fn version_checks_classify_missing_old_broken_and_hung_executables() {
        let missing = "ytfast-fixture-missing-b819bd25";
        let error = Tool::Mpv
            .check(Path::new(missing), Duration::from_secs(1))
            .await
            .unwrap_err();
        assert_eq!(error.command, "brew install mpv");

        let path = std::env::temp_dir().join(format!("ytfast-tool-{:016x}", fastrand::u64(..)));
        for (tool, script, action) in [
            (Tool::Mpv, "echo 'mpv v0.41.0'", None),
            (Tool::Mpv, "echo 'mpv v0.40.0'", Some("upgrade")),
            (Tool::Deno, "echo 'deno 2.3.0 (stable, release)'", None),
            (Tool::Deno, "echo 'deno 2.2.9'", Some("upgrade")),
            (Tool::YtDlp, "echo 2026.11.26.195546", None),
            (Tool::YtDlp, "echo 1.99.999", Some("reinstall")),
            (Tool::Mpv, "echo 0.41.0", Some("reinstall")),
            (Tool::YtDlp, "exit 1", Some("reinstall")),
            (Tool::YtDlp, "exec /bin/sleep 10", Some("reinstall")),
            (Tool::YtDlp, "exec /bin/cat /dev/zero", Some("reinstall")),
        ] {
            std::fs::write(&path, format!("#!/bin/sh\n{script}\n")).unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700)).unwrap();
            let result = tool.check(&path, Duration::from_millis(500)).await;
            if let Some(action) = action {
                let error = result.unwrap_err();
                assert_eq!(error.command, format!("brew {action} {}", tool.name()));
                assert!(error.message.contains(path.to_str().unwrap()));
            } else {
                result.unwrap();
            }
        }
        std::fs::remove_file(path).unwrap();
    }
}
