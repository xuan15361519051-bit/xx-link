use super::{
    installer_handoff::{directory, run_cmds},
    installer_shell::get_known_folder,
    is_elevated, is_self_service_running, HKLM_PREFIX,
};
use hbb_common::{
    anyhow::{self, anyhow},
    bail, config::edition, log, ResultType,
};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{self, ErrorKind},
    os::windows::{fs::MetadataExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    thread::sleep,
    time::{Duration, Instant},
};
use windows::Win32::{
    Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT, UI::Shell::FOLDERID_ProgramFiles,
};
use winreg::{
    enums::{HKEY_LOCAL_MACHINE, KEY_READ, KEY_SET_VALUE},
    RegKey, RegValue,
};

struct Payload {
    relative: PathBuf,
    expected: [u8; 32],
    previous: Option<[u8; 32]>,
}

pub(super) struct Snapshot {
    root: PathBuf,
    backup: PathBuf,
    files: Vec<Payload>,
    key: RegKey,
    values: Vec<(&'static str, Option<RegValue>)>,
    keep: bool,
}

fn digest(path: &Path) -> ResultType<[u8; 32]> {
    let mut hasher = Sha256::new();
    io::copy(&mut fs::File::open(path)?, &mut hasher)?;
    Ok(hasher.finalize().into())
}

fn regular(path: &Path) -> ResultType<bool> {
    match fs::symlink_metadata(path) {
        Ok(m) if m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT.0 != 0 => {
            bail!("Refusing update through reparse point {}", path.display())
        }
        Ok(_) => Ok(true),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e.into()),
    }
}

const RESTORE_MAX_RETRIES: usize = 15;
const RESTORE_RETRY_DELAY: Duration = Duration::from_millis(200);

fn is_runtime_broker_file(relative: &Path) -> bool {
    relative
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| name.eq_ignore_ascii_case(super::WIN_TOPMOST_INJECTED_PROCESS_EXE))
}

fn is_retryable_restore_error(err: &io::Error) -> bool {
    err.kind() == ErrorKind::PermissionDenied || err.raw_os_error() == Some(32)
}

fn retry_fs_op<F>(mut op: F, max_retries: usize, delay: Duration) -> io::Result<()>
where
    F: FnMut() -> io::Result<()>,
{
    let mut attempt = 0;
    loop {
        match op() {
            Ok(()) => return Ok(()),
            Err(err) if attempt < max_retries && is_retryable_restore_error(&err) => {
                attempt += 1;
                sleep(delay);
            }
            Err(err) => return Err(err),
        }
    }
}

fn capture(
    source: &Path,
    root: &Path,
    backup: &Path,
    relative: &Path,
    files: &mut Vec<Payload>,
) -> ResultType<()> {
    for entry in fs::read_dir(source.join(relative))? {
        let entry = entry?;
        let name = relative.join(entry.file_name());
        if is_runtime_broker_file(&name) {
            continue;
        }
        let current = root.join(&name);
        let exists = regular(&current)?;
        if !regular(&entry.path())? {
            bail!("Update source disappeared");
        }
        if entry.file_type()?.is_dir() {
            fs::create_dir(backup.join(&name))?;
            capture(source, root, backup, &name, files)?;
            continue;
        }
        let previous = if exists {
            let hash = digest(&current)?;
            let saved = backup.join(&name);
            fs::copy(&current, &saved)?;
            if digest(&saved)? != hash {
                bail!("Backup verification failed for {}", name.display());
            }
            Some(hash)
        } else {
            None
        };
        files.push(Payload {
            relative: name,
            expected: digest(&entry.path())?,
            previous,
        });
    }
    Ok(())
}

fn verify(root: &Path, files: &[Payload]) -> ResultType<()> {
    for file in files {
        if is_runtime_broker_file(&file.relative) {
            continue;
        }
        let path = root.join(&file.relative);
        if !regular(&path)? || digest(&path)? != file.expected {
            bail!("Incomplete update at {}", path.display());
        }
    }
    Ok(())
}

fn restore(root: &Path, backup: &Path, files: &[Payload]) -> ResultType<()> {
    let mut first_err: Option<anyhow::Error> = None;
    for file in files {
        if is_runtime_broker_file(&file.relative) {
            continue;
        }
        let path = root.join(&file.relative);
        let exists = match regular(&path) {
            Ok(v) => v,
            Err(err) => {
                if first_err.is_none() {
                    first_err = Some(err);
                }
                continue;
            }
        };
        if let Some(hash) = file.previous {
            if exists && digest(&path).is_ok_and(|d| d == hash) {
                continue;
            }
            let saved = backup.join(&file.relative);
            if let Err(err) = retry_fs_op(
                || fs::copy(&saved, &path).map(|_| ()),
                RESTORE_MAX_RETRIES,
                RESTORE_RETRY_DELAY,
            ) {
                log::warn!("Failed to restore {}: {}", path.display(), err);
                if first_err.is_none() {
                    first_err = Some(err.into());
                }
                continue;
            }
            match digest(&path) {
                Ok(d) if d == hash => {}
                Ok(_) => {
                    if first_err.is_none() {
                        first_err = Some(anyhow!("Restore verification failed for {}", path.display()));
                    }
                }
                Err(err) => {
                    if first_err.is_none() {
                        first_err = Some(err);
                    }
                }
            }
        } else if exists {
            if let Err(err) = retry_fs_op(
                || fs::remove_file(&path),
                RESTORE_MAX_RETRIES,
                RESTORE_RETRY_DELAY,
            ) {
                log::warn!("Failed to remove {}: {}", path.display(), err);
                if first_err.is_none() {
                    first_err = Some(err.into());
                }
            }
        }
    }
    if let Some(err) = first_err {
        return Err(err);
    }
    Ok(())
}

fn check_service() -> ResultType<()> {
    let mut consecutive = 0;
    for _ in 0..24 {
        sleep(Duration::from_millis(500));
        if is_self_service_running() {
            consecutive += 1;
            if consecutive == 4 {
                return Ok(());
            }
        } else {
            consecutive = 0;
        }
    }
    bail!("DeskLink service did not remain running");
}

fn check_version(root: &Path) -> ResultType<()> {
    let mut child = Command::new(root.join(edition::EXE))
        .current_dir(root)
        .arg("--version")
        .creation_flags(0x08000000) // CREATE_NO_WINDOW
        .stdout(Stdio::piped())
        .spawn()?;
    let start = Instant::now();
    while child.try_wait()?.is_none() {
        if start.elapsed() >= Duration::from_secs(10) {
            child.kill()?;
            child.wait()?;
            bail!("Installed version probe timed out");
        }
        sleep(Duration::from_millis(100));
    }
    let output = child.wait_with_output()?;
    if !output.status.success() || String::from_utf8_lossy(&output.stdout).trim() != crate::VERSION
    {
        bail!("Installed version probe failed");
    }
    Ok(())
}

impl Snapshot {
    pub(super) fn prepare(
        src_exe: &str,
        path: &str,
        key: &str,
        msi: Option<bool>,
    ) -> ResultType<Option<Self>> {
        if msi == Some(true) || crate::get_app_name() != edition::APP_NAME || !is_elevated(None)? {
            return Ok(None);
        }
        let root = get_known_folder(&FOLDERID_ProgramFiles)?.join(edition::APP_NAME);
        let exe = Path::new(src_exe);
        if !root.to_string_lossy().eq_ignore_ascii_case(path)
            || !exe.ends_with(edition::EXE)
            || exe
                .to_string_lossy()
                .eq_ignore_ascii_case(&root.join(edition::EXE).to_string_lossy())
        {
            return Ok(None);
        }
        for parent in root.ancestors() {
            regular(parent)?;
        }
        let source = exe
            .parent()
            .ok_or_else(|| anyhow!("Missing update source"))?;
        for name in [
            "librustdesk.dll",
            "flutter_windows.dll",
            "data/app.so",
            "data/icudtl.dat",
        ] {
            if !source.join(name).is_file() {
                bail!("Missing update component {name}");
            }
        }
        let key = RegKey::predef(HKEY_LOCAL_MACHINE).open_subkey_with_flags(
            key.strip_prefix(HKLM_PREFIX)
                .ok_or_else(|| anyhow!("Unexpected install key"))?,
            KEY_READ | KEY_SET_VALUE,
        )?;
        let mut values = Vec::new();
        for name in [
            "DisplayIcon",
            "DisplayVersion",
            "Version",
            "BuildDate",
            "VersionMajor",
            "VersionMinor",
            "VersionBuild",
            "EstimatedSize",
        ] {
            let value = match key.get_raw_value(name) {
                Ok(value) => Some(value),
                Err(e) if e.kind() == ErrorKind::NotFound => None,
                Err(e) => return Err(e.into()),
            };
            values.push((name, value));
        }
        let backup = directory::path()?;
        directory::create(&backup)?;
        let mut snapshot = Self {
            root,
            backup,
            files: Vec::new(),
            key,
            values,
            keep: false,
        };
        capture(
            source,
            &snapshot.root,
            &snapshot.backup,
            Path::new(""),
            &mut snapshot.files,
        )?;
        Ok(Some(snapshot))
    }

    fn rollback(&self, running: bool) -> ResultType<()> {
        let pid = std::process::id();
        let stop_cmd = super::stop_service_and_wait_cmd(
            edition::APP_NAME,
            &format!(" /FI \"PID ne {pid}\""),
            "desklink_rollback_stopped",
        );
        run_cmds(stop_cmd, false, "rollback")?;
        let mut first_err: Option<anyhow::Error> = None;
        if let Err(err) = restore(&self.root, &self.backup, &self.files) {
            first_err = Some(err);
        } else {
            for (name, value) in &self.values {
                let res = if let Some(value) = value {
                    self.key
                        .set_raw_value(*name, value)
                        .map_err(anyhow::Error::from)
                } else {
                    match self.key.delete_value(*name) {
                        Ok(()) => Ok(()),
                        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
                        Err(e) => Err(e.into()),
                    }
                };
                if let Err(err) = res {
                    if first_err.is_none() {
                        first_err = Some(err);
                    }
                }
            }
        }
        if running {
            let start_res = run_cmds(
                format!("sc start {}", edition::APP_NAME),
                false,
                "service recovery",
            )
            .and_then(|_| check_service());
            if let Err(err) = start_res {
                log::warn!("Best-effort DeskLink service restart during rollback failed: {err}");
                if first_err.is_none() {
                    first_err = Some(err);
                }
            }
        }
        if let Some(err) = first_err {
            return Err(err);
        }
        Ok(())
    }

    pub(super) fn finish(mut self, result: ResultType<()>, running: bool) -> ResultType<()> {
        let health = result.and_then(|_| {
            verify(&self.root, &self.files)?;
            check_version(&self.root)?;
            if running {
                check_service()?;
            }
            Ok(())
        });
        if let Err(reason) = health {
            if let Err(error) = self.rollback(running) {
                self.keep = true;
                bail!(
                    "Update failed ({reason}); recovery failed ({error}); backup: {}",
                    self.backup.display()
                );
            }
            bail!("Update failed ({reason}); restored previous version");
        }
        Ok(())
    }
}

impl Drop for Snapshot {
    fn drop(&mut self) {
        if !self.keep {
            if let Err(e) = fs::remove_dir_all(&self.backup) {
                log::warn!(
                    "Failed to clean update backup {}: {e}",
                    self.backup.display()
                );
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn incomplete_update_restores_overwrites_and_preserves_unrelated_files() {
        let tmp = std::env::temp_dir().join(format!("desklink-recovery-{}", uuid::Uuid::new_v4()));
        let (src, live, backup) = (tmp.join("src"), tmp.join("live"), tmp.join("backup"));
        for dir in [&src, &live, &backup] {
            fs::create_dir_all(dir).unwrap();
        }
        fs::create_dir(src.join("data")).unwrap();
        fs::write(src.join("data/new"), b"asset").unwrap();
        fs::write(src.join("app"), b"new").unwrap();
        fs::write(live.join("app"), b"old").unwrap();
        fs::write(live.join("settings"), b"keep").unwrap();
        let mut files = Vec::new();
        capture(&src, &live, &backup, Path::new(""), &mut files).unwrap();
        fs::create_dir(live.join("data")).unwrap();
        fs::write(live.join("data/new"), b"asset").unwrap();
        fs::write(live.join("app"), b"new").unwrap();
        verify(&live, &files).unwrap();
        fs::write(live.join("app"), b"bad").unwrap();
        assert!(verify(&live, &files).is_err());
        restore(&live, &backup, &files).unwrap();
        assert_eq!(fs::read(live.join("app")).unwrap(), b"old");
        assert_eq!(fs::read(live.join("settings")).unwrap(), b"keep");
        assert!(!live.join("data/new").exists());
        fs::remove_dir_all(tmp).unwrap();
    }

    #[test]
    fn runtime_broker_is_excluded_from_capture_and_verify() {
        let tmp = std::env::temp_dir().join(format!("desklink-broker-{}", uuid::Uuid::new_v4()));
        let (src, live, backup) = (tmp.join("src"), tmp.join("live"), tmp.join("backup"));
        for dir in [&src, &live, &backup] {
            fs::create_dir_all(dir).unwrap();
        }
        fs::write(src.join("app"), b"new-app").unwrap();
        fs::write(src.join(hbb_common::config::edition::BROKER), b"old-broker").unwrap();
        fs::write(live.join("app"), b"old-app").unwrap();
        fs::write(live.join(hbb_common::config::edition::BROKER), b"win-updated-broker").unwrap();
        let mut files = Vec::new();
        capture(&src, &live, &backup, Path::new(""), &mut files).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].relative, PathBuf::from("app"));
        fs::write(live.join("app"), b"new-app").unwrap();
        verify(&live, &files).unwrap();
        let synthetic = vec![Payload {
            relative: PathBuf::from(hbb_common::config::edition::BROKER),
            expected: [0u8; 32],
            previous: Some([1u8; 32]),
        }];
        verify(&live, &synthetic).unwrap();
        restore(&live, &backup, &synthetic).unwrap();
        assert_eq!(
            fs::read(live.join(hbb_common::config::edition::BROKER)).unwrap(),
            b"win-updated-broker"
        );
        fs::remove_dir_all(tmp).unwrap();
    }

    #[test]
    fn retry_fs_op_retries_sharing_violation_and_stops_on_fatal_error() {
        let mut attempts = 0;
        retry_fs_op(
            || {
                attempts += 1;
                if attempts < 3 {
                    Err(io::Error::from_raw_os_error(32))
                } else {
                    Ok(())
                }
            },
            5,
            Duration::from_millis(1),
        )
        .unwrap();
        assert_eq!(attempts, 3);

        let mut fatal_attempts = 0;
        let err = retry_fs_op(
            || {
                fatal_attempts += 1;
                Err(io::Error::new(ErrorKind::NotFound, "missing"))
            },
            5,
            Duration::from_millis(1),
        )
        .unwrap_err();
        assert_eq!(err.kind(), ErrorKind::NotFound);
        assert_eq!(fatal_attempts, 1);
    }
}
