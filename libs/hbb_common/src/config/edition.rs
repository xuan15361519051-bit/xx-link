// Cargo tracks option_env! so an edition switch also rebuilds cached native libraries.
pub const COMMUNITY: bool = cfg!(any(windows, target_os = "android"))
    && match option_env!("DESKLINK_EDITION") {
        Some(value) => !matches!(value.as_bytes(), b"official"),
        None => true,
    };

pub const APP_NAME: &str = if COMMUNITY {
    "XXLinkCommunity"
} else {
    "DeskLink"
};
pub const DISPLAY_NAME: &str = if COMMUNITY {
    "XX Link Community"
} else {
    "XX Link"
};
pub const EXE: &str = if COMMUNITY {
    "XXLinkCommunity.exe"
} else {
    "DeskLink.exe"
};
pub const DIRECT_PORT: u16 = if COMMUNITY { 21318 } else { 21218 };
pub const DISCOVERY_PORT: u16 = if COMMUNITY { 21319 } else { 21219 };
pub const WINDOW_CLASS: &str = if COMMUNITY {
    "XXLINKCOMMUNITY_FLUTTER_WIN32_WINDOW"
} else {
    "DESKLINK_FLUTTER_WIN32_WINDOW"
};
pub const BROKER: &str = if COMMUNITY {
    "RuntimeBroker_xxlinkcommunity.exe"
} else {
    "RuntimeBroker_rustdesk.exe"
};
pub const VERIFIED_PREFIX: &str = if COMMUNITY {
    "xxlinkcommunity-verified-"
} else {
    "desklink-verified-"
};
