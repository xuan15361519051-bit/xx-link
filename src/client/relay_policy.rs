use hbb_common::tokio::time::{Duration, Instant};

const LIMIT: Duration = Duration::from_secs(300);
const WARNING: Duration = Duration::from_secs(60);
// Match the longest file clipboard response timeout (Windows ContextSend).
#[cfg(any(target_os = "windows", feature = "unix-file-copy-paste", test))]
const CLIPBOARD_WAIT: Duration = Duration::from_secs(30);

#[derive(Default)]
pub(super) enum RelayPolicy {
    #[default]
    Inactive,
    Manual,
    Temporary {
        deadline: Instant,
        clipboard_until: Option<Instant>,
    },
}

#[derive(Debug, PartialEq, Eq)]
pub(super) enum RelayStatus {
    Inactive,
    Manual,
    Transfer,
    Remaining(u64),
    Expired,
}

impl RelayStatus {
    pub(super) fn wire_value(&self) -> Option<String> {
        match self {
            Self::Inactive | Self::Expired => None,
            Self::Manual => Some("manual".into()),
            Self::Transfer => Some("transfer".into()),
            Self::Remaining(seconds) => Some(seconds.to_string()),
        }
    }
}

impl RelayPolicy {
    pub(super) fn connected(now: Instant, direct: bool, desktop: bool, manual: bool) -> Self {
        if direct || !desktop {
            Self::Inactive
        } else if manual {
            Self::Manual
        } else {
            Self::Temporary {
                deadline: now + LIMIT,
                clipboard_until: None,
            }
        }
    }

    // Clipboard file streams have no job in read_jobs/write_jobs or final completion event.
    #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste", test))]
    pub(super) fn clipboard_chunk(&mut self, now: Instant) {
        if let Self::Temporary {
            clipboard_until, ..
        } = self
        {
            *clipboard_until = Some(now + CLIPBOARD_WAIT);
        }
    }

    pub(super) fn clipboard_active(&self, now: Instant) -> bool {
        matches!(self, Self::Temporary { clipboard_until: Some(until), .. } if now < *until)
    }

    pub(super) fn status(&mut self, now: Instant, has_transfer_or_hold: bool) -> RelayStatus {
        let transferring = has_transfer_or_hold || self.clipboard_active(now);
        match self {
            Self::Inactive => RelayStatus::Inactive,
            Self::Manual => RelayStatus::Manual,
            Self::Temporary { deadline, .. } => {
                if transferring && *deadline <= now + WARNING {
                    *deadline = now + WARNING;
                    return RelayStatus::Transfer;
                }
                if now >= *deadline {
                    return RelayStatus::Expired;
                }
                RelayStatus::Remaining((*deadline - now).as_millis().div_ceil(1000) as u64)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn automatic_relay_warns_in_the_last_minute_and_expires_at_five() {
        let start = Instant::now();
        let mut policy = RelayPolicy::connected(start, false, true, false);
        let mut at = |seconds| policy.status(start + Duration::from_secs(seconds), false);
        assert_eq!(at(0), RelayStatus::Remaining(300));
        assert_eq!(at(239), RelayStatus::Remaining(61));
        assert_eq!(at(240), RelayStatus::Remaining(60));
        assert_eq!(at(299), RelayStatus::Remaining(1));
        assert_eq!(at(300), RelayStatus::Expired);
    }

    #[test]
    fn direct_manual_and_non_desktop_sessions_never_expire() {
        let now = Instant::now();
        let later = now + LIMIT + WARNING;
        for (direct, desktop, manual, expected) in [
            (true, true, false, RelayStatus::Inactive),
            (false, true, true, RelayStatus::Manual),
            (false, false, false, RelayStatus::Inactive),
        ] {
            let mut policy = RelayPolicy::connected(now, direct, desktop, manual);
            assert_eq!(policy.status(later, false), expected);
        }
    }

    #[test]
    fn active_file_copies_keep_a_warning_window_after_the_last_transfer() {
        let start = Instant::now();
        let mut policy = RelayPolicy::connected(start, false, true, false);
        assert_eq!(policy.status(start + LIMIT, true), RelayStatus::Transfer);
        let end = start + LIMIT + WARNING;
        policy.clipboard_chunk(end);
        assert_eq!(policy.status(end, false), RelayStatus::Transfer);
        let last = end + Duration::from_secs(29);
        assert_eq!(policy.status(last, false), RelayStatus::Transfer);
        assert_eq!(
            policy.status(end + CLIPBOARD_WAIT, false),
            RelayStatus::Remaining(59)
        );
        assert_eq!(policy.status(last + WARNING, false), RelayStatus::Expired);
    }

    #[test]
    fn ineligible_relay_stays_inactive_and_hold_prevents_expiry() {
        let start = Instant::now();
        let later = start + LIMIT + WARNING;
        let mut inactive = RelayPolicy::connected(start, false, false, false);
        assert_eq!(inactive.status(later, false), RelayStatus::Inactive);

        let mut temp = RelayPolicy::connected(start, false, true, false);
        assert_eq!(temp.status(start + LIMIT, true), RelayStatus::Transfer);
        assert_eq!(
            temp.status(start + LIMIT + Duration::from_secs(30), true),
            RelayStatus::Transfer
        );
        assert_eq!(
            temp.status(start + LIMIT + Duration::from_secs(30) + WARNING, false),
            RelayStatus::Expired
        );
    }
}
