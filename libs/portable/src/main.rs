#![windows_subsystem = "windows"]

use std::{
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use bin_reader::{normalize_path, BinaryReader};

pub mod bin_reader;
#[cfg(windows)]
mod ui;

#[cfg(windows)]
const APP_METADATA: &[u8] = include_bytes!("../app_metadata.toml");
#[cfg(not(windows))]
const APP_METADATA: &[u8] = &[];
const APP_METADATA_CONFIG: &str = "meta.toml";
const META_LINE_PREFIX_TIMESTAMP: &str = "timestamp = ";
const META_LINE_PREFIX_FILE: &str = "file = ";
const APP_PREFIX: &str = if cfg!(community) {
    "xxlinkcommunity"
} else {
    "desklink"
};
#[cfg(windows)]
const VERIFIED_UPDATE_FILE_PREFIX: &str = if cfg!(community) {
    "xxlinkcommunity-verified-"
} else {
    "desklink-verified-"
};
const APPNAME_RUNTIME_ENV_KEY: &str = "RUSTDESK_APPNAME";
#[cfg(windows)]
const SET_FOREGROUND_WINDOW_ENV_KEY: &str = "SET_FOREGROUND_WINDOW";

// The extraction directory follows whatever executable the payload asks for, so a
// custom client gets its own directory instead of sharing RustDesk's. Falls back to
// APP_PREFIX when no package is injected, which keeps stock builds unchanged.
fn app_dir_name(exe: &str) -> String {
    Path::new(&exe.replace('\\', "/"))
        .file_stem()
        .and_then(|stem| stem.to_str())
        .map(|stem| stem.trim().to_lowercase())
        .filter(|stem| !stem.is_empty())
        .unwrap_or_else(|| APP_PREFIX.to_owned())
}

fn is_timestamp_matches(dir: &Path, ts: &mut u64) -> bool {
    let Ok(app_metadata) = std::str::from_utf8(APP_METADATA) else {
        return true;
    };
    for line in app_metadata.lines() {
        if line.starts_with(META_LINE_PREFIX_TIMESTAMP) {
            if let Ok(stored_ts) = line.replace(META_LINE_PREFIX_TIMESTAMP, "").parse::<u64>() {
                *ts = stored_ts;
                break;
            }
        }
    }
    if *ts == 0 {
        return true;
    }

    if let Ok(content) = std::fs::read_to_string(dir.join(APP_METADATA_CONFIG)) {
        for line in content.lines() {
            if line.starts_with(META_LINE_PREFIX_TIMESTAMP) {
                if let Ok(stored_ts) = line.replace(META_LINE_PREFIX_TIMESTAMP, "").parse::<u64>() {
                    return *ts == stored_ts;
                }
            }
        }
    }
    false
}

fn write_meta(dir: &Path, ts: u64, package_paths: &[String]) {
    let meta_file = dir.join(APP_METADATA_CONFIG);
    let mut content = format!("{}{}\n", META_LINE_PREFIX_TIMESTAMP, ts);
    for path in package_paths {
        content.push_str(&format!("{}{}\n", META_LINE_PREFIX_FILE, path));
    }
    if let Err(err) = std::fs::write(&meta_file, content) {
        eprintln!("failed to write {}: {}", meta_file.display(), err);
    }
}

fn is_setup_installer_exe(exe: &str) -> bool {
    let normalized = exe.replace('\\', "/");
    let name = Path::new(&normalized)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(exe)
        .trim()
        .to_lowercase();
    name.ends_with("install.exe")
        || name.ends_with("setup.exe")
        || name.contains("-install(")
        || name.contains("-setup(")
}

#[cfg(any(windows, test))]
fn path_components_ci(path: &Path) -> Vec<String> {
    use std::path::Component;

    let raw = path.to_string_lossy().replace('/', "\\");
    let trimmed = raw.strip_prefix(r"\\?\").unwrap_or(&raw);
    let mut parts = Vec::new();
    for comp in Path::new(trimmed).components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                if parts.len() > 2 {
                    parts.pop();
                }
            }
            other => parts.push(other.as_os_str().to_string_lossy().to_lowercase()),
        }
    }
    parts
}

#[cfg(any(windows, test))]
fn is_exe_in_dir(exe_path: &Path, dir: &Path) -> bool {
    let resolved_dir = std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let resolved_exe = std::fs::canonicalize(exe_path).unwrap_or_else(|_| exe_path.to_path_buf());
    let dir_parts = path_components_ci(&resolved_dir);
    let exe_parts = path_components_ci(&resolved_exe);
    !dir_parts.is_empty()
        && exe_parts.len() > dir_parts.len()
        && exe_parts[..dir_parts.len()] == dir_parts[..]
}

fn previous_package_files(dir: &Path) -> Vec<String> {
    let Ok(content) = std::fs::read_to_string(dir.join(APP_METADATA_CONFIG)) else {
        return Vec::new();
    };
    content
        .lines()
        .filter_map(|line| line.strip_prefix(META_LINE_PREFIX_FILE))
        .map(|path| path.trim().to_owned())
        .collect()
}

// meta.toml is plain text in a user-writable directory, and it now drives deletion,
// so the path is rebuilt from plain components rather than joined as written. A
// prefix, root or parent component would otherwise escape the extraction directory:
// Path::join replaces the base entirely when given an absolute path.
fn resolve_within(dir: &Path, relative: &str) -> Option<PathBuf> {
    use std::path::Component;
    let mut path = dir.to_path_buf();
    let mut any = false;
    for component in Path::new(&relative.replace('\\', "/")).components() {
        match component {
            Component::Normal(part) => {
                // A drive-relative name like "C:x" parses as Normal, and only a
                // Windows host would classify "C:/..." as a Prefix, so the colon is
                // rejected outright rather than relying on the host's parser.
                if part.to_string_lossy().contains(':') {
                    return None;
                }
                path.push(part);
                any = true;
            }
            Component::CurDir => {}
            _ => return None,
        }
    }
    if any {
        Some(path)
    } else {
        None
    }
}

// A customer who drops a branding asset gets a package without it, and the file
// would otherwise linger in an existing extraction and keep being used. The wipe
// cannot cover this: it is keyed on the packer's build timestamp, which is now the
// same for every customer of a release.
fn remove_dropped_package_files_with<F>(
    dir: &Path,
    current: &[String],
    mut remove_file: F,
) -> Vec<String>
where
    F: FnMut(&Path) -> std::io::Result<()>,
{
    let keep: std::collections::HashSet<String> =
        current.iter().map(|p| normalize_path(p)).collect();
    let mut failed = Vec::new();
    for previous in previous_package_files(dir) {
        if keep.contains(&normalize_path(&previous)) {
            continue;
        }
        let Some(path) = resolve_within(dir, &previous) else {
            continue;
        };
        if path.is_file() {
            println!("removing dropped {}", previous);
            if let Err(error) = remove_file(&path) {
                eprintln!("failed to remove dropped {}: {}", previous, error);
                failed.push(previous);
            }
        }
    }
    failed
}

fn remove_dropped_package_files(dir: &Path, current: &[String]) -> Vec<String> {
    remove_dropped_package_files_with(dir, current, |path| std::fs::remove_file(path))
}

fn try_extract_dir(reader: &BinaryReader, target_dir: &Path, ts: u64) -> std::io::Result<()> {
    let mut metadata_paths = reader.package_paths.clone();
    metadata_paths.extend(remove_dropped_package_files(
        target_dir,
        &reader.package_paths,
    ));
    for file in reader.files.iter() {
        file.write_to_file(target_dir)?;
    }
    write_meta(target_dir, ts, &metadata_paths);
    Ok(())
}

fn extract_with_fallback(
    reader: &BinaryReader,
    dir: &Path,
    clear: bool,
    ts: u64,
    ts_matches: bool,
) -> Option<PathBuf> {
    if clear || !ts_matches {
        #[cfg(windows)]
        win::terminate_processes_in_dir(dir);
        std::fs::remove_dir_all(dir).ok();
    }

    if let Err(err) = try_extract_dir(reader, dir, ts) {
        eprintln!(
            "failed to extract into {}: {}; falling back",
            dir.display(),
            err
        );
        let fallback_dir = dir.with_file_name(format!("{}-{}", app_dir_name(&reader.exe), ts));
        if fallback_dir == dir {
            return None;
        }
        #[cfg(windows)]
        win::terminate_processes_in_dir(&fallback_dir);
        std::fs::remove_dir_all(&fallback_dir).ok();
        if let Err(fallback_err) = try_extract_dir(reader, &fallback_dir, ts) {
            eprintln!(
                "failed to extract into fallback {}: {}",
                fallback_dir.display(),
                fallback_err
            );
            return None;
        }
        Some(fallback_dir)
    } else {
        Some(dir.to_path_buf())
    }
}

fn setup(
    reader: BinaryReader,
    dir: Option<PathBuf>,
    clear: bool,
    _args: &Vec<String>,
    _ui: &mut bool,
) -> Option<PathBuf> {
    let dir = if let Some(dir) = dir {
        dir
    } else {
        // home dir
        if let Some(dir) = dirs::data_local_dir() {
            dir.join(app_dir_name(&reader.exe))
        } else {
            eprintln!("not found data local dir");
            return None;
        }
    };

    let mut ts = 0;
    let ts_matches = is_timestamp_matches(&dir, &mut ts);
    if clear || !ts_matches {
        #[cfg(windows)]
        if _args.is_empty() {
            *_ui = true;
            ui::setup();
        }
    }

    let target_dir = extract_with_fallback(&reader, &dir, clear, ts, ts_matches)?;
    #[cfg(windows)]
    win::copy_runtime_broker(&target_dir);
    #[cfg(linux)]
    reader.configure_permission(&target_dir);
    Some(target_dir.join(&reader.exe))
}

fn use_null_stdio() -> bool {
    #[cfg(windows)]
    {
        // When running in CMD on Windows 7, using Stdio::inherit() with spawn returns an "invalid handle" error.
        // Since using Stdio::null() didn’t cause any issues, and determining whether the program is launched from CMD or by double-clicking would require calling more APIs during startup, we also use Stdio::null() when launched by double-clicking on Windows 7.
        let is_windows_7 = is_windows_7();
        println!("is windows7: {}", is_windows_7);
        return is_windows_7;
    }
    #[cfg(not(windows))]
    false
}

#[cfg(windows)]
fn is_windows_7() -> bool {
    use windows::Wdk::System::SystemServices::RtlGetVersion;
    use windows::Win32::System::SystemInformation::OSVERSIONINFOW;

    unsafe {
        let mut version_info = OSVERSIONINFOW::default();
        version_info.dwOSVersionInfoSize = std::mem::size_of::<OSVERSIONINFOW>() as u32;

        if RtlGetVersion(&mut version_info).is_ok() {
            // Windows 7 is version 6.1
            println!(
                "Windows version: {}.{}",
                version_info.dwMajorVersion, version_info.dwMinorVersion
            );
            return version_info.dwMajorVersion == 6 && version_info.dwMinorVersion == 1;
        }
    }
    false
}

fn has_install_or_update_arg(args: &[String]) -> bool {
    args.iter()
        .any(|arg| matches!(arg.as_str(), "--update" | "--install" | "--silent-install"))
}

#[cfg(any(windows, test))]
fn needs_protected_temp_dir(elevated: bool, args: &[String]) -> bool {
    elevated || has_install_or_update_arg(args)
}

#[cfg(windows)]
fn setup_protected(reader: BinaryReader, args: &[String], ui: &mut bool) -> Result<PathBuf, String> {
    let dir = win::create_protected_temp_dir()?;
    let mut ts = 0;
    let _ = is_timestamp_matches(&dir, &mut ts);
    if args.is_empty() {
        *ui = true;
        ui::setup();
    }
    if let Err(err) = try_extract_dir(&reader, &dir, ts) {
        let _ = std::fs::remove_dir_all(&dir);
        return Err(format!(
            "failed to extract into protected directory {}: {}",
            dir.display(),
            err
        ));
    }
    win::copy_runtime_broker(&dir);
    Ok(dir.join(&reader.exe))
}

fn execute(path: PathBuf, args: Vec<String>, _ui: bool) {
    println!("executing {}", path.display());
    let wait_for_exit = has_install_or_update_arg(&args);
    // setup env
    let exe = std::env::current_exe().unwrap_or_default();
    let exe_name = exe.file_name().unwrap_or_default();
    // run executable
    let mut cmd = Command::new(path);
    cmd.args(args);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(winapi::um::winbase::CREATE_NO_WINDOW);
        if _ui {
            cmd.env(SET_FOREGROUND_WINDOW_ENV_KEY, "1");
        }
    }

    cmd.env(APPNAME_RUNTIME_ENV_KEY, exe_name);
    if use_null_stdio() {
        cmd.stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
    } else {
        cmd.stdin(Stdio::inherit())
            .stdout(Stdio::inherit())
            .stderr(Stdio::inherit());
    }
    let _child = cmd.spawn();

    if wait_for_exit {
        match _child {
            Ok(mut child) => {
                #[cfg(windows)]
                if _ui {
                    unsafe {
                        winapi::um::winuser::AllowSetForegroundWindow(child.id());
                    }
                }
                match child.wait() {
                    Ok(status) => {
                        if !status.success() {
                            std::process::exit(status.code().unwrap_or(1));
                        }
                    }
                    Err(e) => {
                        eprintln!("failed waiting for child process: {:?}", e);
                        std::process::exit(1);
                    }
                }
            }
            Err(e) => {
                eprintln!("{:?}", e);
                std::process::exit(1);
            }
        }
        return;
    }

    #[cfg(windows)]
    if _ui {
        match _child {
            Ok(child) => unsafe {
                winapi::um::winuser::AllowSetForegroundWindow(child.id() as u32);
            },
            Err(e) => {
                eprintln!("{:?}", e);
            }
        }
    }
}

fn main() -> Result<(), String> {
    let mut args = Vec::new();
    let mut arg_exe = Default::default();
    let mut i = 0;
    for arg in std::env::args() {
        if i == 0 {
            arg_exe = arg.clone();
        } else {
            args.push(arg);
        }
        i += 1;
    }
    let click_setup = args.is_empty()
        && (is_setup_installer_exe(&arg_exe)
            || (!arg_exe.to_lowercase().ends_with(".exe")
                && std::env::current_exe()
                    .ok()
                    .and_then(|p| p.to_str().map(is_setup_installer_exe))
                    .unwrap_or(false)));
    #[cfg(windows)]
    let quick_support = args.is_empty() && win::is_quick_support_exe(&arg_exe);
    #[cfg(not(windows))]
    let quick_support = false;

    #[cfg(windows)]
    if args.first().is_some_and(|arg| arg == "--update") {
        if let Err(err) = win::schedule_verified_update_cleanup() {
            eprintln!("Failed to schedule verified update file cleanup: {}", err);
        }
    }

    let mut ui = false;
    let reader = BinaryReader::new()?;
    #[cfg(windows)]
    let exe_opt = if needs_protected_temp_dir(win::is_elevated(), &args) {
        Some(setup_protected(reader, &args, &mut ui)?)
    } else {
        setup(
            reader,
            None,
            click_setup || args.contains(&"--silent-install".to_owned()),
            &args,
            &mut ui,
        )
    };
    #[cfg(not(windows))]
    let exe_opt = setup(
        reader,
        None,
        click_setup || args.contains(&"--silent-install".to_owned()),
        &args,
        &mut ui,
    );
    if let Some(exe) = exe_opt {
        if click_setup {
            args = vec!["--install".to_owned()];
        } else if quick_support {
            args = vec!["--quick_support".to_owned()];
        }
        execute(exe, args, ui);
    }
    Ok(())
}

#[cfg(windows)]
mod win {
    use std::{fs, os::windows::process::CommandExt, path::Path, process::Command};

    // Used for privacy mode(magnifier impl).
    pub const RUNTIME_BROKER_EXE: &'static str = "C:\\Windows\\System32\\RuntimeBroker.exe";
    pub const WIN_TOPMOST_INJECTED_PROCESS_EXE: &str = if cfg!(community) {
        "RuntimeBroker_xxlinkcommunity.exe"
    } else {
        "RuntimeBroker_rustdesk.exe"
    };

    pub(super) fn is_elevated() -> bool {
        use std::mem;
        use winapi::um::winnt::HANDLE;

        const TOKEN_QUERY: u32 = 0x0008;
        const TOKEN_ELEVATION_CLASS: u32 = 20;

        #[link(name = "kernel32")]
        extern "system" {
            fn GetCurrentProcess() -> HANDLE;
            fn CloseHandle(hObject: HANDLE) -> winapi::shared::minwindef::BOOL;
        }
        #[link(name = "advapi32")]
        extern "system" {
            fn OpenProcessToken(
                process_handle: HANDLE,
                desired_access: u32,
                token_handle: *mut HANDLE,
            ) -> winapi::shared::minwindef::BOOL;
            fn GetTokenInformation(
                token_handle: HANDLE,
                token_information_class: u32,
                token_information: *mut std::ffi::c_void,
                token_information_length: u32,
                return_length: *mut u32,
            ) -> winapi::shared::minwindef::BOOL;
        }

        let mut token: HANDLE = std::ptr::null_mut();
        let opened = unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) };
        if opened == 0 || token.is_null() {
            return false;
        }
        let mut elevation: u32 = 0;
        let mut ret_len: u32 = 0;
        let ok = unsafe {
            GetTokenInformation(
                token,
                TOKEN_ELEVATION_CLASS,
                (&mut elevation as *mut u32).cast(),
                mem::size_of::<u32>() as u32,
                &mut ret_len,
            )
        };
        unsafe {
            CloseHandle(token);
        }
        ok != 0 && elevation != 0
    }

    fn system_temp_dir() -> Result<std::path::PathBuf, String> {
        use std::{ffi::OsString, os::windows::ffi::OsStringExt, path::PathBuf};

        #[link(name = "kernel32")]
        extern "system" {
            fn GetSystemWindowsDirectoryW(buffer: *mut u16, size: u32) -> u32;
        }

        let mut buf = vec![0u16; 260];
        let mut len = unsafe { GetSystemWindowsDirectoryW(buf.as_mut_ptr(), buf.len() as u32) };
        if len == 0 {
            return Err("GetSystemWindowsDirectoryW failed".to_owned());
        }
        if len as usize >= buf.len() {
            buf.resize(len as usize + 1, 0);
            len = unsafe { GetSystemWindowsDirectoryW(buf.as_mut_ptr(), buf.len() as u32) };
            if len == 0 || len as usize >= buf.len() {
                return Err("GetSystemWindowsDirectoryW failed after resize".to_owned());
            }
        }
        let win_dir = PathBuf::from(OsString::from_wide(&buf[..len as usize]));
        Ok(win_dir.join("Temp"))
    }

    fn has_reparse_parent(path: &Path) -> Result<bool, String> {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;

        for parent in path.ancestors() {
            let metadata = fs::symlink_metadata(parent).map_err(|err| {
                format!(
                    "failed to inspect temporary parent {}: {}",
                    parent.display(),
                    err
                )
            })?;
            if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                return Ok(true);
            }
            if !metadata.is_dir() {
                return Err(format!(
                    "temporary parent is not a regular directory: {}",
                    parent.display()
                ));
            }
        }
        Ok(false)
    }

    fn random_hex_16() -> Result<String, String> {
        use std::ffi::c_void;
        const BCRYPT_USE_SYSTEM_PREFERRED_RNG: u32 = 0x0000_0002;

        #[link(name = "bcrypt")]
        extern "system" {
            fn BCryptGenRandom(
                algorithm: *mut c_void,
                buffer: *mut u8,
                buffer_len: u32,
                flags: u32,
            ) -> i32;
        }

        let mut bytes = [0u8; 16];
        let status = unsafe {
            BCryptGenRandom(
                std::ptr::null_mut(),
                bytes.as_mut_ptr(),
                bytes.len() as u32,
                BCRYPT_USE_SYSTEM_PREFERRED_RNG,
            )
        };
        if status != 0 {
            return Err(format!("BCryptGenRandom failed with status {status:#x}"));
        }
        let mut out = String::with_capacity(32);
        for byte in bytes {
            out.push_str(&format!("{byte:02x}"));
        }
        Ok(out)
    }

    pub(super) fn create_protected_temp_dir() -> Result<std::path::PathBuf, String> {
        use std::{ffi::c_void, mem, os::windows::ffi::OsStrExt};

        const SDDL_REVISION_1: u32 = 1;

        #[repr(C)]
        struct SecurityAttributes {
            n_length: u32,
            lp_security_descriptor: *mut c_void,
            b_inherit_handle: i32,
        }

        #[link(name = "advapi32")]
        extern "system" {
            fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
                string_security_descriptor: *const u16,
                string_sd_revision: u32,
                security_descriptor: *mut *mut c_void,
                security_descriptor_size: *mut u32,
            ) -> i32;
        }
        #[link(name = "kernel32")]
        extern "system" {
            fn CreateDirectoryW(
                path_name: *const u16,
                security_attributes: *const SecurityAttributes,
            ) -> i32;
            fn LocalFree(mem: *mut c_void) -> *mut c_void;
        }

        let temp_dir = system_temp_dir()?;
        if has_reparse_parent(&temp_dir)? {
            return Err(format!(
                "refusing protected extraction under reparse point: {}",
                temp_dir.display()
            ));
        }
        let target = temp_dir.join(format!("{}-portable-{}", super::APP_PREFIX, random_hex_16()?));
        let wide_sddl: Vec<u16> = "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FRFX;;;OW)\0"
            .encode_utf16()
            .collect();
        let wide_path: Vec<u16> = target
            .as_os_str()
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();

        let mut descriptor: *mut c_void = std::ptr::null_mut();
        let converted = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                wide_sddl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                std::ptr::null_mut(),
            )
        };
        if converted == 0 || descriptor.is_null() {
            return Err("failed to build protected directory security descriptor".to_owned());
        }
        let attrs = SecurityAttributes {
            n_length: mem::size_of::<SecurityAttributes>() as u32,
            lp_security_descriptor: descriptor,
            b_inherit_handle: 0,
        };
        let created = unsafe { CreateDirectoryW(wide_path.as_ptr(), &attrs) };
        let last_err = std::io::Error::last_os_error();
        unsafe {
            LocalFree(descriptor);
        }
        if created == 0 {
            return Err(format!(
                "failed to create protected directory {}: {}",
                target.display(),
                last_err
            ));
        }
        Ok(target)
    }

    pub(super) fn schedule_verified_update_cleanup() -> std::io::Result<()> {
        use windows::{
            core::{HSTRING, PCWSTR},
            Win32::Storage::FileSystem::{MoveFileExW, MOVEFILE_DELAY_UNTIL_REBOOT},
        };

        let current_exe = std::env::current_exe()?;
        let is_verified_update = current_exe
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| {
                name.starts_with(super::VERIFIED_UPDATE_FILE_PREFIX) && name.ends_with(".exe")
            });
        if !is_verified_update {
            return Ok(());
        }

        unsafe {
            MoveFileExW(
                &HSTRING::from(current_exe.as_path()),
                PCWSTR::null(),
                MOVEFILE_DELAY_UNTIL_REBOOT,
            )
        }
        .map_err(std::io::Error::other)
    }

    pub(super) fn terminate_processes_in_dir(dir: &Path) {
        use std::{
            ffi::OsString,
            os::windows::ffi::OsStringExt,
            path::PathBuf,
            time::{Duration, Instant},
        };
        use winapi::{
            shared::{
                basetsd::ULONG_PTR,
                minwindef::{BOOL, DWORD, MAX_PATH},
            },
            um::{
                processthreadsapi::{GetCurrentProcessId, OpenProcess, TerminateProcess},
                winbase::QueryFullProcessImageNameW,
                winnt::{
                    HANDLE, LONG, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_TERMINATE,
                    SYNCHRONIZE, WCHAR,
                },
            },
        };

        const TH32CS_SNAPPROCESS: DWORD = 0x00000002;
        const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;

        #[repr(C)]
        struct ProcessEntry32W {
            dw_size: DWORD,
            cnt_usage: DWORD,
            th32_process_id: DWORD,
            th32_default_heap_id: ULONG_PTR,
            th32_module_id: DWORD,
            cnt_threads: DWORD,
            th32_parent_process_id: DWORD,
            pc_pri_class_base: LONG,
            dw_flags: DWORD,
            sz_exe_file: [WCHAR; MAX_PATH],
        }

        #[link(name = "kernel32")]
        extern "system" {
            fn CreateToolhelp32Snapshot(dwFlags: DWORD, th32ProcessID: DWORD) -> HANDLE;
            fn Process32FirstW(hSnapshot: HANDLE, lppe: *mut ProcessEntry32W) -> BOOL;
            fn Process32NextW(hSnapshot: HANDLE, lppe: *mut ProcessEntry32W) -> BOOL;
            fn WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD) -> DWORD;
            fn CloseHandle(hObject: HANDLE) -> BOOL;
        }

        struct HandleGuard(HANDLE);
        impl Drop for HandleGuard {
            fn drop(&mut self) {
                if !self.0.is_null() && self.0 != INVALID_HANDLE_VALUE {
                    unsafe {
                        CloseHandle(self.0);
                    }
                }
            }
        }

        if !dir.exists() {
            return;
        }

        let current_pid = unsafe { GetCurrentProcessId() };
        let snapshot = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
        if snapshot.is_null() || snapshot == INVALID_HANDLE_VALUE {
            return;
        }
        let _snapshot_guard = HandleGuard(snapshot);

        let mut entry: ProcessEntry32W = unsafe { std::mem::zeroed() };
        entry.dw_size = std::mem::size_of::<ProcessEntry32W>() as DWORD;

        let mut terminated_handles = Vec::new();
        let mut has_next = unsafe { Process32FirstW(snapshot, &mut entry) };
        while has_next != 0 {
            let pid = entry.th32_process_id;
            if pid != 0 && pid != current_pid {
                let query_handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
                if !query_handle.is_null() {
                    let _query_guard = HandleGuard(query_handle);
                    let mut buf = vec![0u16; 4096];
                    let mut len = buf.len() as DWORD;
                    let ok = unsafe {
                        QueryFullProcessImageNameW(query_handle, 0, buf.as_mut_ptr(), &mut len)
                    };
                    if ok != 0 && len > 0 {
                        let exe_path = PathBuf::from(OsString::from_wide(&buf[..len as usize]));
                        if super::is_exe_in_dir(&exe_path, dir) {
                            let term_handle =
                                unsafe { OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, 0, pid) };
                            if !term_handle.is_null() {
                                println!(
                                    "terminating stale process {} ({})",
                                    pid,
                                    exe_path.display()
                                );
                                if unsafe { TerminateProcess(term_handle, 1) } != 0 {
                                    terminated_handles.push(HandleGuard(term_handle));
                                } else {
                                    drop(HandleGuard(term_handle));
                                }
                            }
                        }
                    }
                }
            }
            entry.dw_size = std::mem::size_of::<ProcessEntry32W>() as DWORD;
            has_next = unsafe { Process32NextW(snapshot, &mut entry) };
        }

        let deadline = Instant::now() + Duration::from_secs(1);
        for handle in &terminated_handles {
            let remaining_ms = deadline
                .saturating_duration_since(Instant::now())
                .as_millis() as DWORD;
            if remaining_ms == 0 {
                break;
            }
            unsafe {
                WaitForSingleObject(handle.0, remaining_ms);
            }
        }

        let app_so = dir.join("data").join("app.so");
        while app_so.exists() {
            if std::fs::OpenOptions::new()
                .read(true)
                .write(true)
                .open(&app_so)
                .is_ok()
            {
                break;
            }
            if Instant::now() >= deadline {
                break;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
    }

    pub(super) fn copy_runtime_broker(dir: &Path) {
        let src = RUNTIME_BROKER_EXE;
        let tgt = WIN_TOPMOST_INJECTED_PROCESS_EXE;
        let target_file = dir.join(tgt);
        if target_file.exists() {
            if let (Ok(src_file), Ok(tgt_file)) = (fs::read(src), fs::read(&target_file)) {
                let src_md5 = format!("{:x}", md5::compute(&src_file));
                let tgt_md5 = format!("{:x}", md5::compute(&tgt_file));
                if src_md5 == tgt_md5 {
                    return;
                }
            }
        }
        let _allow_err = Command::new("taskkill")
            .args(&["/F", "/IM", tgt])
            .creation_flags(winapi::um::winbase::CREATE_NO_WINDOW)
            .output();
        let _allow_err = std::fs::copy(src, &format!("{}\\{}", dir.to_string_lossy(), tgt));
    }

    /// Check if the executable is a Quick Support version.
    /// Note: This function must be kept in sync with `src/core_main.rs`.
    #[inline]
    pub(super) fn is_quick_support_exe(exe: &str) -> bool {
        let exe = exe.to_lowercase();
        exe.contains("-qs-") || exe.contains("-qs.exe") || exe.contains("_qs.exe")
    }
}

#[cfg(test)]
mod meta_tests {
    use super::*;
    use crate::bin_reader::BinaryData;

    fn make_binary_data(path: &str, content: &[u8]) -> BinaryData {
        let mut compressed = Vec::new();
        {
            let mut writer = brotli::CompressorWriter::new(&mut compressed, 4096, 1, 22);
            std::io::Write::write_all(&mut writer, content).unwrap();
        }
        let digest = format!("{:x}", md5::compute(content));
        BinaryData {
            md5_code: Box::leak(digest.into_bytes().into_boxed_slice()),
            raw: Box::leak(compressed.into_boxed_slice()),
            path: path.to_owned(),
        }
    }

    #[test]
    fn resolve_within_rejects_paths_that_escape() {
        let base = Path::new("/base");
        assert_eq!(
            resolve_within(base, "./data/logo.png"),
            Some(base.join("data").join("logo.png"))
        );
        assert_eq!(
            resolve_within(base, ".\\data\\logo.png"),
            Some(base.join("data").join("logo.png"))
        );
        // meta.toml is user-writable, so these must not reach remove_file.
        assert_eq!(resolve_within(base, "../../etc/passwd"), None);
        assert_eq!(resolve_within(base, "/etc/passwd"), None);
        assert_eq!(resolve_within(base, "C:\\Windows\\System32\\x.dll"), None);
        assert_eq!(resolve_within(base, "."), None);
        assert_eq!(resolve_within(base, ""), None);
    }

    #[test]
    fn setup_installer_exe_matches_setup_and_install_variants() {
        assert!(is_setup_installer_exe("DeskLink-1.5.3-windows-x64-setup.exe"));
        assert!(is_setup_installer_exe(
            r"C:\Users\Tester\Downloads\DeskLink-1.5.3-windows-x64-setup.exe"
        ));
        assert!(is_setup_installer_exe(
            "DeskLink-1.5.3-windows-x64-setup(1).exe"
        ));
        assert!(is_setup_installer_exe(
            "DESKLINK-1.5.3-WINDOWS-X64-SETUP(2).EXE"
        ));
        assert!(is_setup_installer_exe("rustdesk-install.exe"));
        assert!(is_setup_installer_exe("rustdesk-install(1).exe"));
        assert!(!is_setup_installer_exe("DeskLink.exe"));
        assert!(!is_setup_installer_exe("DeskLink-qs.exe"));
        assert!(!is_setup_installer_exe(
            r"C:\Downloads\my-setup(1)\DeskLink.exe"
        ));
    }

    #[test]
    fn exe_dir_containment_is_strictly_scoped() {
        let dir = Path::new(r"C:\nonexistent-portable-test\Local\desklink");
        assert!(is_exe_in_dir(
            Path::new(r"C:\nonexistent-portable-test\Local\desklink\DeskLink.exe"),
            dir
        ));
        assert!(is_exe_in_dir(
            Path::new(r"c:\nonexistent-portable-test\local\desklink\.\DeskLink.exe"),
            dir
        ));
        assert!(!is_exe_in_dir(
            Path::new(r"C:\nonexistent-portable-test\Local\desklink-12345\DeskLink.exe"),
            dir
        ));
        assert!(!is_exe_in_dir(
            Path::new(r"C:\Program Files\DeskLink\DeskLink.exe"),
            dir
        ));
        assert!(!is_exe_in_dir(dir, dir));
    }

    #[cfg(windows)]
    #[test]
    fn fallback_extracts_cleanly_when_primary_file_is_locked() {
        use std::os::windows::fs::OpenOptionsExt;

        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("desklink-portable-fallback-{}", unique));
        let primary_dir = root.join("desklink");
        let primary_data_dir = primary_dir.join("data");
        std::fs::create_dir_all(&primary_data_dir).unwrap();

        let locked_app_so = primary_data_dir.join("app.so");
        std::fs::write(&locked_app_so, b"old-18443-app").unwrap();
        let lock_guard = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .share_mode(0)
            .open(&locked_app_so)
            .unwrap();

        let reader = BinaryReader {
            files: vec![
                make_binary_data("./DeskLink.exe", b"new-desklink-exe"),
                make_binary_data("./data/app.so", b"new-weifeng-app"),
            ],
            exe: "./DeskLink.exe".to_owned(),
            package_paths: Vec::new(),
        };

        let ts = 1765086000123u64;
        let extracted = extract_with_fallback(&reader, &primary_dir, true, ts, false);
        let expected_fallback = root.join(format!("desklink-{}", ts));

        assert_eq!(extracted.as_deref(), Some(expected_fallback.as_path()));
        assert!(!primary_dir.join(APP_METADATA_CONFIG).exists());
        assert_eq!(
            std::fs::read(expected_fallback.join("DeskLink.exe")).unwrap(),
            b"new-desklink-exe"
        );
        assert_eq!(
            std::fs::read(expected_fallback.join("data").join("app.so")).unwrap(),
            b"new-weifeng-app"
        );
        let fallback_meta =
            std::fs::read_to_string(expected_fallback.join(APP_METADATA_CONFIG)).unwrap();
        assert!(fallback_meta.contains(&format!("{}{}", META_LINE_PREFIX_TIMESTAMP, ts)));

        drop(lock_guard);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn protected_temp_dir_policy_matches_elevation_and_install_args() {
        assert!(!needs_protected_temp_dir(false, &[]));
        assert!(!needs_protected_temp_dir(
            false,
            &["--quick_support".to_owned()]
        ));
        assert!(needs_protected_temp_dir(true, &[]));
        assert!(needs_protected_temp_dir(false, &["--update".to_owned()]));
        assert!(needs_protected_temp_dir(false, &["--install".to_owned()]));
        assert!(needs_protected_temp_dir(
            false,
            &["--silent-install".to_owned()]
        ));
    }
}
