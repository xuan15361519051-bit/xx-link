fn main() {
    println!("cargo:rerun-if-env-changed=DESKLINK_EDITION");
    println!("cargo:rerun-if-changed=../../res/icon.ico");
    println!("cargo:rerun-if-changed=../../res/manifest.xml");
    #[cfg(windows)]
    {
        use std::io::Write;
        let mut res = winres::WindowsResource::new();
        if std::env::var("DESKLINK_EDITION").as_deref() != Ok("official") {
            println!("cargo:rustc-cfg=community");
            res.set("ProductName", "XX Link Community")
                .set("FileDescription", "XX Link Community")
                .set("OriginalFilename", "XXLinkCommunity.exe");
        }
        res.set_icon("../../res/icon.ico")
            .set_language(winapi::um::winnt::MAKELANGID(
                winapi::um::winnt::LANG_ENGLISH,
                winapi::um::winnt::SUBLANG_ENGLISH_US,
            ))
            .set_manifest_file("../../res/manifest.xml");
        match res.compile() {
            Err(e) => {
                write!(std::io::stderr(), "{}", e).unwrap();
                std::process::exit(1);
            }
            Ok(_) => {}
        }
    }
}
