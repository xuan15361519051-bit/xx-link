use hbb_common::tokio::time::{Duration, Instant};

// A removed Wi-Fi address is positive evidence of a network change. A quiet
// socket or a failed route lookup alone must not interrupt a viable session.
pub(super) async fn lost_interface(ip: std::net::IpAddr) -> bool {
    !ip.is_unspecified()
        && !ip.is_loopback()
        && matches!(
            hbb_common::tokio::net::UdpSocket::bind((ip, 0)).await,
            Err(e) if e.kind() == std::io::ErrorKind::AddrNotAvailable
        )
}

#[derive(Default)]
pub(super) struct VideoHealth {
    waiting_since: Option<Instant>,
    started: bool,
    waiting_for_video: bool,
    input: bool,
    previous_input: bool,
    stage: u8,
    pub(super) last_action: &'static str,
}

impl VideoHealth {
    pub(super) fn input(&mut self) {
        self.input = true;
    }

    // A static editor or a lone click may legitimately produce no new video.
    // Only arm on startup, undelivered video, or sustained interactive input.
    pub(super) fn tick(&mut self, now: Instant, received: bool, presented: bool) -> Option<bool> {
        let interacting = self.input && self.previous_input;
        self.previous_input = std::mem::take(&mut self.input);
        if presented {
            self.started = true;
            self.waiting_for_video = false;
            self.waiting_since = None;
            if self.stage != 0 {
                self.last_action = "recovered";
            }
            self.stage = 0;
            return None;
        }
        if received || !self.started {
            self.waiting_for_video = true;
        }
        if self.started && !self.waiting_for_video && !received && !interacting {
            self.waiting_since = None;
            self.stage = 0;
            return None;
        }
        let age = now.duration_since(*self.waiting_since.get_or_insert(now));
        match self.stage {
            0 if age >= Duration::from_secs(2) => {
                self.stage = 1;
                self.last_action = if self.started { "stalled" } else { "first" };
                Some(false)
            }
            1 if age >= Duration::from_secs(5) => {
                self.stage = 2;
                self.last_action = "decoder";
                Some(true)
            }
            2 if age >= Duration::from_secs(9) => {
                self.stage = 3;
                self.last_action = "retry";
                None
            }
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn startup_retries_are_bounded_and_idle_desktops_stay_quiet() {
        let mut health = VideoHealth::default();
        let start = Instant::now();
        let mut actions = Vec::new();
        for sec in 0..30 {
            if let Some(reset) = health.tick(start + Duration::from_secs(sec), false, false) {
                actions.push((sec, reset));
            }
        }
        assert_eq!(actions, [(2, false), (5, true)]);
        assert_eq!(health.last_action, "retry");
        let one_frame = start + Duration::from_millis(30_001);
        health.tick(one_frame, true, true);
        health.input();
        for sec in 31..120 {
            assert_eq!(
                health.tick(start + Duration::from_secs(sec), false, false),
                None
            );
        }
    }

    #[test]
    fn missing_output_recovers_without_a_second_refresh() {
        let mut health = VideoHealth::default();
        let start = Instant::now();
        health.tick(start, true, true);
        health.tick(start + Duration::from_secs(1), true, false);
        assert_eq!(
            health.tick(start + Duration::from_secs(3), false, false),
            Some(false)
        );
        health.tick(start + Duration::from_secs(4), true, true);
        assert_eq!(
            health.tick(start + Duration::from_secs(7), false, false),
            None
        );
        assert_eq!(health.last_action, "recovered");
    }

    #[test]
    fn transient_interaction_on_static_desktop_clears_waiting_since() {
        let mut health = VideoHealth::default();
        let start = Instant::now();
        health.tick(start, true, true);
        // Sustained input for 2 ticks arms waiting_since at t=2.
        health.input();
        assert_eq!(health.tick(start + Duration::from_secs(1), false, false), None);
        health.input();
        assert_eq!(health.tick(start + Duration::from_secs(2), false, false), None);
        // Input stops on a static desktop: waiting_since and stage must clear immediately.
        assert_eq!(health.tick(start + Duration::from_secs(3), false, false), None);
        assert!(health.waiting_since.is_none());
        assert_eq!(health.stage, 0);
        // Later ticks stay quiet instead of escalating from t=2.
        assert_eq!(health.tick(start + Duration::from_secs(5), false, false), None);
        assert_eq!(health.tick(start + Duration::from_secs(8), false, false), None);
        // Fresh sustained input starts from a new timestamp instead of firing immediately.
        health.input();
        assert_eq!(health.tick(start + Duration::from_secs(9), false, false), None);
        health.input();
        assert_eq!(health.tick(start + Duration::from_secs(10), false, false), None);
        assert_eq!(health.waiting_since, Some(start + Duration::from_secs(10)));
    }
}
