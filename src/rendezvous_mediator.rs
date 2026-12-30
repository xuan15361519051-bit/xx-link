use std::{
    collections::{hash_map::RandomState, HashMap, HashSet, VecDeque},
    hash::BuildHasher,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        Arc, RwLock,
    },
    time::{Duration, Instant},
};

use uuid::Uuid;

use hbb_common::{
    allow_err,
    anyhow::{self, bail},
    config::{self, option2bool, use_ws, Config, CONNECT_TIMEOUT, REG_INTERVAL, RENDEZVOUS_PORT},
    futures::future::join_all,
    log,
    protobuf::Message as _,
    rendezvous_proto::*,
    sleep,
    socket_client::{self, is_ipv4},
    tokio::{
        self,
        net::{TcpListener, UdpSocket},
        select,
        sync::{mpsc, oneshot, Mutex, Notify},
        task::JoinSet,
        time::{self, interval, sleep_until, Instant as TokioInstant},
    },
    udp::FramedSocket,
    webrtc::WebRTCStream,
    AddrMangle, IntoTargetAddr, ResultType, Stream, TargetAddr,
};
use base::config::keys::*;

use crate::{
    check_port,
    common::{
        connect_tcp_direct, new_direct_udp_for_direct, new_udp_for_direct, rebind_udp_for_direct,
    },
    server::{check_zombie, new as new_server, ConnectionMeta, ServerPtr},
};

type Message = RendezvousMessage;

fn connection_meta(
    control_permissions: Option<ControlPermissions>,
    controlled_context: Option<ControlledContext>,
) -> ConnectionMeta {
    ConnectionMeta {
        control_permissions,
        controlled_context,
    }
}

// Relays this peer put in its punch replies, from its `relay-server` option or a rendezvous
// server. A genuine RequestRelay echoes one back; this bounds where a request can send this peer,
// it does not authenticate the request.
static REPORTED_RELAYS: std::sync::Mutex<VecDeque<(String, Instant)>> =
    std::sync::Mutex::new(VecDeque::new());
const MAX_REPORTED_RELAYS: usize = 32;
// Far longer than a controller's direct attempts before it asks for the relay, yet a relay
// dropped from the configuration stops being accepted.
const REPORTED_RELAY_TTL: Duration = Duration::from_secs(600);

fn remember_reported_relay(relay_server: &str, now: Instant) {
    let relay_server = check_port(relay_server, config::RELAY_PORT);
    let mut relays = REPORTED_RELAYS.lock().unwrap();
    relays.retain(|(r, at)| {
        *r != relay_server && now.saturating_duration_since(*at) < REPORTED_RELAY_TTL
    });
    if relays.len() >= MAX_REPORTED_RELAYS {
        relays.pop_front();
    }
    relays.push_back((relay_server, now));
}

fn is_reported_relay(relay_server: &str, now: Instant) -> bool {
    let relay_server = check_port(relay_server, config::RELAY_PORT);
    REPORTED_RELAYS.lock().unwrap().iter().any(|(r, at)| {
        *r == relay_server && now.saturating_duration_since(*at) < REPORTED_RELAY_TTL
    })
}

lazy_static::lazy_static! {
    static ref SOLVING_PK_MISMATCH: Mutex<String> = Default::default();
    static ref LAST_MSG: Mutex<(SocketAddr, Instant)> = Mutex::new((SocketAddr::new([0; 4].into(), 0), Instant::now()));
    static ref LAST_RELAY_MSG: Mutex<(SocketAddr, Instant)> = Mutex::new((SocketAddr::new([0; 4].into(), 0), Instant::now()));
    static ref WEBRTC_ICE_TXS: Mutex<HashMap<String, IceRoute>> = Default::default();
    static ref ICE_DIGEST_STATE: RandomState = Default::default();
}
/// Remote ICE candidates buffered per session while the answerer applies them. Same depth as the
/// controller's own buffer (`Client::MAX_PENDING_WEBRTC_ICE`), though that one evicts its oldest
/// where a full channel here refuses the newest.
const MAX_PENDING_REMOTE_ICE: usize = 64;
/// Queued candidates remembered so the controller's re-send is skipped instead of taking a slot
/// of its own. Far more than an honest peer gathers, at eight bytes each.
const ICE_DEDUP_WINDOW: usize = 256;
/// Answerers between an offer and an open data channel. An offer arrives before any password or
/// accept prompt, and each one builds a peer connection that binds a socket per interface and
/// runs ICE for up to `CONNECT_TIMEOUT`, where a forged TCP punch costs one connect. Past this
/// many the offer is declined, and the controller carries on over punch and relay as it does
/// for a peer without WebRTC. A guard against pathological setup concurrency, above what
/// legitimate controllers reach at once in the seconds ICE takes; once the channel is open the
/// connection is one like any other, and the connection layer bounds unauthenticated
/// connections in number and in time for every transport alike.
const MAX_WEBRTC_ANSWERERS: usize = 16;
static WEBRTC_ANSWERERS: AtomicUsize = AtomicUsize::new(0);

/// One of the `MAX_WEBRTC_ANSWERERS` slots, given back on drop.
struct AnswererSlot;

impl AnswererSlot {
    fn take() -> Option<Self> {
        WEBRTC_ANSWERERS
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
                (n < MAX_WEBRTC_ANSWERERS).then(|| n + 1)
            })
            .ok()
            .map(|_| Self)
    }
}

impl Drop for AnswererSlot {
    fn drop(&mut self) {
        WEBRTC_ANSWERERS.fetch_sub(1, Ordering::AcqRel);
    }
}

/// Punches in flight: each holds a socket of its own and waits up to `CONNECT_TIMEOUT` for the
/// peer, and neither request behind them needs authentication, anyone who knows this id can ask
/// hbbs to have us open one. A place is given up the moment the peer's session is up, so it
/// stands for that wait and nothing past it: the places turn over on their own, within
/// `CONNECT_TIMEOUT` and the few seconds a punch's phases add to it, and at the limit an arrival
/// is declined rather than an older punch cut short. Declined is the listen alone, never the
/// reply: that carries the WebRTC answer and the v6 address as well, and those go on without a
/// v4 punch.
///
/// Two pools, so that neither transport pays for the other's crowd: a connection costs a place in
/// each, the controller's preferred request punching UDP and its TCP fallback request punching
/// TCP, and the transports that lose the race hold theirs for the whole wait.
struct PunchPool {
    places: AtomicUsize,
    max: usize,
}

/// UDP over v4 and v6. A request that carries a v6 address costs two, until the one the peer
/// does not use times out.
static UDP_PUNCHES: PunchPool = PunchPool::new(32);
/// The TCP punch's listener, and the LAN listen a FetchLocalAddr opens, which is that listener
/// again.
static TCP_PUNCHES: PunchPool = PunchPool::new(32);

impl PunchPool {
    const fn new(max: usize) -> Self {
        Self {
            places: AtomicUsize::new(0),
            max,
        }
    }

    fn take(&'static self) -> Option<PunchSlot> {
        self.places
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
                (n < self.max).then(|| n + 1)
            })
            .ok()
            .map(|_| PunchSlot(self))
    }

    /// For a request that punches over both, v4 first: at the last place it is then the v6
    /// punch that goes without, whatever order the two listens start in - v4 is the one the
    /// peer can count on, v6 the one it may have no route for.
    fn take_pair(&'static self, v4: bool, v6: bool) -> (Option<PunchSlot>, Option<PunchSlot>) {
        let v4 = v4.then(|| self.take()).flatten();
        let v6 = v6.then(|| self.take()).flatten();
        (v4, v6)
    }
}

/// One of a pool's places, given back on drop.
pub(crate) struct PunchSlot(&'static PunchPool);

impl Drop for PunchSlot {
    fn drop(&mut self) {
        self.0.places.fetch_sub(1, Ordering::AcqRel);
    }
}
// The rendezvous ICE route is reachable without a prior punch and the peer decides how many
// candidates it sends, so these sites would let someone else set how much this machine writes to
// its log file. One line a minute each, carrying the suppressed count.
const ICE_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);
/// A declined punch is one line a minute, carrying the number it stands for, for the same
/// reason: the peer decides how often it asks.
const PUNCH_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);
static UNKNOWN_ICE_SESSION_LOG: hbb_common::log_throttle::LogThrottle =
    hbb_common::log_throttle::LogThrottle::new(ICE_LOG_INTERVAL);
static REJECTED_REMOTE_ICE_LOG: hbb_common::log_throttle::LogThrottle =
    hbb_common::log_throttle::LogThrottle::new(ICE_LOG_INTERVAL);
static FULL_ICE_QUEUE_LOG: hbb_common::log_throttle::LogThrottle =
    hbb_common::log_throttle::LogThrottle::new(ICE_LOG_INTERVAL);

struct IceRoute {
    tx: mpsc::Sender<String>,
    recent: VecDeque<u64>,
}

impl IceRoute {
    fn new(tx: mpsc::Sender<String>) -> Self {
        Self {
            tx,
            recent: VecDeque::new(),
        }
    }

    /// Keeps `queue` the only way onto the channel, so nothing reaches it unrecorded.
    fn is_same_channel(&self, other: &mpsc::Sender<String>) -> bool {
        self.tx.same_channel(other)
    }

    /// Skip the controller's re-send of a candidate already queued: the ICE agent that dedups
    /// repeats is downstream of this queue, so the copy would spend a slot of its own.
    /// False means the candidate was dropped.
    fn queue(&mut self, candidate: String) -> bool {
        let digest = ICE_DIGEST_STATE.hash_one(candidate.as_str());
        if self.recent.contains(&digest) {
            // Only honest about the drop if the route is still alive to have taken it.
            return !self.tx.is_closed();
        }
        // Recorded once queued, never before: a refused candidate stays repairable by the re-send.
        if self.tx.try_send(candidate).is_err() {
            return false;
        }
        if self.recent.len() >= ICE_DEDUP_WINDOW {
            self.recent.pop_front();
        }
        self.recent.push_back(digest);
        true
    }
}

static SHOULD_EXIT: AtomicBool = AtomicBool::new(false);
static MANUAL_RESTARTED: AtomicBool = AtomicBool::new(false);
static MANUAL_RESTART_NOTIFY: Notify = Notify::const_new();
static SENT_REGISTER_PK: AtomicBool = AtomicBool::new(false);
pub(crate) static NEEDS_DEPLOY: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "android")]
static NOTIFIED_NEEDS_DEPLOY: AtomicBool = AtomicBool::new(false);
// register_pk retry interval (ms) when device is awaiting deployment
const DEPLOY_RETRY_INTERVAL: i64 = 30_000;
lazy_static::lazy_static! {
    static ref LAST_NOT_DEPLOYED_REGISTER: Mutex<Option<Instant>> = Mutex::new(None);
}

// Single source of truth for the "awaiting deployment" backoff. The server has
// already told us this device is not in its db; until the operator runs
// `rustdesk --deploy --token <api_token>` there is no point re-running the
// register path more often than DEPLOY_RETRY_INTERVAL. Gating in the timer
// loops (rather than only inside register_pk) also avoids the
// last_register_sent / fails / latency / UDP-rebind churn the loop would
// otherwise spin on while no response ever comes back.
async fn deploy_register_throttled() -> bool {
    if !NEEDS_DEPLOY.load(Ordering::SeqCst) {
        return false;
    }
    LAST_NOT_DEPLOYED_REGISTER
        .lock()
        .await
        .map(|t| (t.elapsed().as_millis() as i64) < DEPLOY_RETRY_INTERVAL)
        .unwrap_or(false)
}

#[cfg(target_os = "android")]
fn notify_android_needs_deploy() {
    if NOTIFIED_NEEDS_DEPLOY.load(Ordering::SeqCst) {
        return;
    }
    let event = serde_json::json!({ "name": "android_needs_deploy" }).to_string();
    if matches!(
        crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event),
        Some(true)
    ) {
        NOTIFIED_NEEDS_DEPLOY.store(true, Ordering::SeqCst);
    }
}

#[cfg(target_os = "android")]
pub(crate) fn reset_needs_deploy_notification() {
    NEEDS_DEPLOY.store(false, Ordering::SeqCst);
    NOTIFIED_NEEDS_DEPLOY.store(false, Ordering::SeqCst);
}

async fn wait_for_retry(delay: f32, restarted: tokio::sync::futures::Notified<'_>) {
    select! {
        _ = sleep(delay) => {}
        _ = restarted => {}
    }
}

#[derive(Clone)]
pub struct RendezvousMediator {
    addr: TargetAddr<'static>,
    host: String,
    host_prefix: String,
    keep_alive: i32,
}

impl RendezvousMediator {
    pub fn restart() {
        SHOULD_EXIT.store(true, Ordering::SeqCst);
        MANUAL_RESTARTED.store(true, Ordering::SeqCst);
        MANUAL_RESTART_NOTIFY.notify_waiters();
        log::info!("server restart");
    }

    pub async fn start_all() {
        crate::test_nat_type();
        if config::is_outgoing_only() {
            loop {
                sleep(1.).await;
            }
        }
        crate::hbbs_http::sync::start();
        #[cfg(target_os = "windows")]
        if !config::edition::COMMUNITY && crate::platform::is_installed() && crate::is_server() {
            crate::updater::start_auto_update();
        }
        check_zombie();
        let server = new_server();
        if config::option2bool("stop-service", &Config::get_option("stop-service")) {
            crate::test_rendezvous_server();
        }
        let server_cloned = server.clone();
        tokio::spawn(async move {
            direct_server(server_cloned).await;
        });
        let server_ts = server.clone();
        tokio::spawn(async move {
            tailscale_direct_server(server_ts).await;
        });
        #[cfg(target_os = "android")]
        let start_lan_listening = true;
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let start_lan_listening = crate::platform::is_installed();
        if start_lan_listening {
            std::thread::spawn(move || {
                allow_err!(super::lan::start_listening());
            });
        }
        scrap::codec::test_av1();
        *LAST_NOT_DEPLOYED_REGISTER.lock().await = None;
        loop {
            let timeout = Arc::new(RwLock::new(CONNECT_TIMEOUT));
            let conn_start_time = Instant::now();
            *SOLVING_PK_MISMATCH.lock().await = "".to_owned();
            if !config::option2bool("stop-service", &Config::get_option("stop-service"))
                && !crate::platform::installing_service()
            {
                let mut futs = Vec::new();
                let servers = Config::get_rendezvous_servers();
                SHOULD_EXIT.store(false, Ordering::SeqCst);
                MANUAL_RESTARTED.store(false, Ordering::SeqCst);
                for host in servers.clone() {
                    let server = server.clone();
                    let timeout = timeout.clone();
                    futs.push(tokio::spawn(async move {
                        if let Err(err) = Self::start(server, host).await {
                            let err = format!("rendezvous mediator error: {err}");
                            // When user reboot, there might be below error, waiting too long
                            // (CONNECT_TIMEOUT 18s) will make user think there is bug
                            if err.contains("10054") || err.contains("11001") {
                                // No such host is known. (os error 11001)
                                // An existing connection was forcibly closed by the remote host. (os error 10054): also happens for UDP
                                *timeout.write().unwrap() = 3000;
                            }
                            log::error!("{err}");
                        }
                        // SHOULD_EXIT here is to ensure once one exits, the others also exit.
                        SHOULD_EXIT.store(true, Ordering::SeqCst);
                    }));
                }
                join_all(futs).await;
            } else {
                server.write().unwrap().close_connections();
            }
            Config::reset_online();
            let timeout = *timeout.read().unwrap();
            // Subscribe before checking the flag so a restart cannot miss the wait.
            let restarted = MANUAL_RESTART_NOTIFY.notified();
            if !MANUAL_RESTARTED.load(Ordering::SeqCst) {
                let elapsed = conn_start_time.elapsed().as_millis() as u64;
                if elapsed < timeout {
                    wait_for_retry(((timeout - elapsed) / 1000) as _, restarted).await;
                }
            } else {
                // https://github.com/rustdesk/rustdesk/issues/12233
                sleep(0.033).await;
            }
        }
    }

    fn get_host_prefix(host: &str) -> String {
        host.split(".")
            .next()
            .map(|x| {
                if x.parse::<i32>().is_ok() {
                    host.to_owned()
                } else {
                    x.to_owned()
                }
            })
            .unwrap_or(host.to_owned())
    }

    pub async fn start_udp(server: ServerPtr, host: String) -> ResultType<()> {
        let host = check_port(&host, RENDEZVOUS_PORT);
        log::info!("start udp: {host}");
        let (mut socket, mut addr) = new_udp_for_direct(&host, CONNECT_TIMEOUT).await?;
        let refresh_host = host.clone();
        tokio::spawn(async move {
            crate::common::refresh_host_nat_type_if_stale(&refresh_host).await;
        });
        let mut rz = Self {
            addr: addr.clone(),
            host: host.clone(),
            host_prefix: Self::get_host_prefix(&host),
            keep_alive: crate::DEFAULT_KEEP_ALIVE,
        };

        let mut timer = crate::rustdesk_interval(interval(crate::TIMER_OUT));
        const MIN_REG_TIMEOUT: i64 = 3_000;
        const MAX_REG_TIMEOUT: i64 = 30_000;
        let mut reg_timeout = MIN_REG_TIMEOUT;
        const MAX_FAILS1: i64 = 2;
        const MAX_FAILS2: i64 = 4;
        const DNS_INTERVAL: i64 = 60_000;
        const HOST_NAT_REFRESH_CHECK_INTERVAL: Duration = Duration::from_secs(60);
        let mut fails = 0;
        let mut last_register_resp: Option<Instant> = None;
        let mut last_register_sent: Option<Instant> = None;
        let mut last_dns_check = Instant::now();
        let mut last_nat_refresh_check = Instant::now();
        let mut old_latency = 0;
        let mut ema_latency = 0;
        loop {
            let mut update_latency = || {
                last_register_resp = Some(Instant::now());
                fails = 0;
                reg_timeout = MIN_REG_TIMEOUT;
                let mut latency = last_register_sent
                    .map(|x| x.elapsed().as_micros() as i64)
                    .unwrap_or(0);
                last_register_sent = None;
                if latency < 0 || latency > 1_000_000 {
                    return;
                }
                if ema_latency == 0 {
                    ema_latency = latency;
                } else {
                    ema_latency = latency / 30 + (ema_latency * 29 / 30);
                    latency = ema_latency;
                }
                let mut n = latency / 5;
                if n < 3000 {
                    n = 3000;
                }
                if (latency - old_latency).abs() > n || old_latency <= 0 {
                    Config::update_latency(&host, latency);
                    log::debug!("Latency of {}: {}ms", host, latency as f64 / 1000.);
                    old_latency = latency;
                }
            };
            select! {
                n = socket.next() => {
                    match n {
                        Some(Ok((bytes, _))) => {
                            if let Ok(msg) = Message::parse_from_bytes(&bytes) {
                                rz.handle_resp(msg.union, Sink::Framed(&mut socket, &addr), &server, &mut update_latency).await?;
                            } else {
                                log::debug!("Non-protobuf message bytes received: {:?}", bytes);
                            }
                        },
                        Some(Err(e)) => bail!("Failed to receive next: {}", e),  // maybe socks5 tcp disconnected
                        None => {
                            bail!("Socket receive none. Maybe socks5 server is down.");
                        },
                    }
                },
                _ = timer.tick() => {
                    if SHOULD_EXIT.load(Ordering::SeqCst) {
                        break;
                    }
                    // The server already told us this device is not deployed. Skip
                    // the whole register / fails / latency / UDP-rebind path until
                    // DEPLOY_RETRY_INTERVAL elapses, otherwise the loop spins every
                    // few seconds (log spam + misapplied network-recovery rebind)
                    // until the operator runs `rustdesk --deploy`.
                    if deploy_register_throttled().await {
                        continue;
                    }
                    if last_nat_refresh_check.elapsed() >= HOST_NAT_REFRESH_CHECK_INTERVAL {
                        last_nat_refresh_check = Instant::now();
                        let refresh_host = rz.host.clone();
                        tokio::spawn(async move {
                            crate::common::refresh_host_nat_type_if_stale(&refresh_host).await;
                        });
                    }
                    let now = Some(Instant::now());
                    let expired = last_register_resp.map(|x| x.elapsed().as_millis() as i64 >= REG_INTERVAL).unwrap_or(true);
                    let timeout = last_register_sent.map(|x| x.elapsed().as_millis() as i64 >= reg_timeout).unwrap_or(false);
                    // temporarily disable exponential backoff for android before we add wakeup trigger to force connect in android
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    if crate::using_public_server() { // only turn on this for public server, may help DDNS self-hosting user.
                        if timeout && reg_timeout < MAX_REG_TIMEOUT {
                            reg_timeout += MIN_REG_TIMEOUT;
                        }
                    }
                    if timeout || (last_register_sent.is_none() && expired) {
                        if timeout {
                            fails += 1;
                            if fails >= MAX_FAILS2 {
                                Config::update_latency(&host, -1);
                                old_latency = 0;
                                if last_dns_check.elapsed().as_millis() as i64 > DNS_INTERVAL {
                                    // in some case of network reconnect (dial IP network),
                                    // old UDP socket not work any more after network recover
                                    if let Some((s, new_addr)) =
                                        rebind_udp_for_direct(&rz.host, socket.local_addr()).await?
                                    {
                                        socket = s;
                                        rz.addr = new_addr.clone();
                                        addr = new_addr;
                                        let refresh_host = rz.host.clone();
                                        tokio::spawn(async move {
                                            crate::common::refresh_host_nat_type_if_stale(&refresh_host)
                                                .await;
                                        });
                                        last_nat_refresh_check = Instant::now();
                                    }
                                    last_dns_check = Instant::now();
                                }
                            } else if fails >= MAX_FAILS1 {
                                Config::update_latency(&host, 0);
                                old_latency = 0;
                            }
                        }
                        rz.register_peer(Sink::Framed(&mut socket, &addr)).await?;
                        last_register_sent = now;
                    }
                }
            }
        }
        Ok(())
    }

    #[inline]
    async fn handle_resp(
        &mut self,
        msg: Option<rendezvous_message::Union>,
        sink: Sink<'_>,
        server: &ServerPtr,
        update_latency: &mut impl FnMut(),
    ) -> ResultType<()> {
        match msg {
            Some(rendezvous_message::Union::RegisterPeerResponse(rpr)) => {
                update_latency();
                if rpr.request_pk {
                    log::info!("request_pk received from {}", self.host);
                    self.register_pk(sink).await?;
                }
            }
            Some(rendezvous_message::Union::RegisterPkResponse(rpr)) => {
                update_latency();
                match rpr.result.enum_value() {
                    Ok(register_pk_response::Result::OK) => {
                        Config::set_key_confirmed(true);
                        Config::set_host_key_confirmed(&self.host_prefix, true);
                        *SOLVING_PK_MISMATCH.lock().await = "".to_owned();
                        NEEDS_DEPLOY.store(false, Ordering::SeqCst);
                        #[cfg(target_os = "android")]
                        reset_needs_deploy_notification();
                    }
                    Ok(register_pk_response::Result::UUID_MISMATCH) => {
                        self.handle_uuid_mismatch(sink).await?;
                    }
                    Ok(register_pk_response::Result::NOT_DEPLOYED) => {
                        if !NEEDS_DEPLOY.load(Ordering::SeqCst) {
                            log::warn!("Server requires deployment. Run `rustdesk --deploy --token <api_token>` on this device.");
                        }
                        NEEDS_DEPLOY.store(true, Ordering::SeqCst);
                        // Clear key_confirmed so the UI reflects the truth: this device is
                        // not currently registered. Covers the case where an online device
                        // was deleted by an admin while running.
                        Config::set_key_confirmed(false);
                        Config::set_host_key_confirmed(&self.host_prefix, false);
                        #[cfg(target_os = "android")]
                        notify_android_needs_deploy();
                    }
                    _ => {
                        log::error!("unknown RegisterPkResponse");
                    }
                }
                if rpr.keep_alive > 0 {
                    self.keep_alive = rpr.keep_alive * 1000;
                    log::info!("keep_alive: {}ms", self.keep_alive);
                }
            }
            Some(rendezvous_message::Union::PunchHole(ph)) => {
                let rz = self.clone();
                let server = server.clone();
                tokio::spawn(async move {
                    allow_err!(rz.handle_punch_hole(ph, server).await);
                });
            }
            Some(rendezvous_message::Union::RequestRelay(rr)) => {
                let rz = self.clone();
                let server = server.clone();
                tokio::spawn(async move {
                    allow_err!(rz.handle_request_relay(rr, server).await);
                });
            }
            Some(rendezvous_message::Union::FetchLocalAddr(fla)) => {
                let rz = self.clone();
                let server = server.clone();
                tokio::spawn(async move {
                    allow_err!(rz.handle_intranet(fla, server).await);
                });
            }
            Some(rendezvous_message::Union::IceCandidate(ice)) => {
                let queued = {
                    let mut txs = WEBRTC_ICE_TXS.lock().await;
                    txs.get_mut(&ice.session_key)
                        .map(|route| route.queue(ice.candidate))
                };
                match queued {
                    Some(false) => {
                        if let Some(n) = FULL_ICE_QUEUE_LOG.due() {
                            log::debug!("dropped {} ICE candidate(s): queue full or closed", n);
                        }
                    }
                    None => {
                        if let Some(n) = UNKNOWN_ICE_SESSION_LOG.due() {
                            log::debug!(
                                "dropped {} ICE candidate(s) for unknown WebRTC session key, last: {}",
                                n,
                                ice.session_key
                            );
                        }
                    }
                    _ => {}
                }
            }
            _ => {}
        }
        Ok(())
    }

    pub async fn start_tcp(server: ServerPtr, host: String) -> ResultType<()> {
        let host = check_port(&host, RENDEZVOUS_PORT);
        log::info!("start tcp: {}", hbb_common::websocket::check_ws(&host));
        let mut conn = connect_tcp_direct(host.clone(), CONNECT_TIMEOUT).await?;
        let key = crate::get_key(true).await;
        crate::secure_tcp(&mut conn, &key).await?;
        let mut rz = Self {
            addr: conn.local_addr().into_target_addr()?,
            host: host.clone(),
            host_prefix: Self::get_host_prefix(&host),
            keep_alive: crate::DEFAULT_KEEP_ALIVE,
        };
        let mut timer = crate::rustdesk_interval(interval(crate::TIMER_OUT));
        let mut last_register_sent: Option<Instant> = None;
        let mut last_recv_msg = Instant::now();
        // we won't support connecting to multiple rendzvous servers any more, so we can use a global variable here.
        Config::set_host_key_confirmed(&rz.host_prefix, false);
        loop {
            let mut update_latency = || {
                let latency = last_register_sent
                    .map(|x| x.elapsed().as_micros() as i64)
                    .unwrap_or(0);
                Config::update_latency(&host, latency);
                log::debug!("Latency of {}: {}ms", host, latency as f64 / 1000.);
            };
            select! {
                res = conn.next() => {
                    last_recv_msg = Instant::now();
                    let bytes = res.ok_or_else(|| anyhow::anyhow!("Rendezvous connection is reset by the peer"))??;
                    if bytes.is_empty() {
                        // After fixing frequent register_pk, for websocket, nginx need to set proxy_read_timeout to more than 60 seconds, eg: 120s
                        // https://serverfault.com/questions/1060525/why-is-my-websocket-connection-gets-closed-in-60-seconds
                        conn.send_bytes(bytes::Bytes::new()).await?;
                        continue; // heartbeat
                    }
                    let msg = Message::parse_from_bytes(&bytes)?;
                    rz.handle_resp(msg.union, Sink::Stream(&mut conn), &server, &mut update_latency).await?
                }
                _ = timer.tick() => {
                    if SHOULD_EXIT.load(Ordering::SeqCst) {
                        break;
                    }
                    // https://www.emqx.com/en/blog/mqtt-keep-alive
                    if last_recv_msg.elapsed().as_millis() as u64 > rz.keep_alive as u64 * 3 / 2 {
                        bail!("Rendezvous connection is timeout");
                    }
                    if (!Config::get_key_confirmed() ||
                        !Config::get_host_key_confirmed(&rz.host_prefix)) &&
                        last_register_sent.map(|x| x.elapsed().as_millis() as i64).unwrap_or(REG_INTERVAL) >= REG_INTERVAL {
                        rz.register_pk(Sink::Stream(&mut conn)).await?;
                        last_register_sent = Some(Instant::now());
                    }
                }
            }
        }
        Ok(())
    }

    pub async fn start(server: ServerPtr, host: String) -> ResultType<()> {
        log::info!("start rendezvous mediator of {}", host);
        //If the investment agent type is http or https, then tcp forwarding is enabled.
        if (cfg!(debug_assertions) && option_env!("TEST_TCP").is_some())
            || Config::is_proxy()
            || use_ws()
            || crate::is_udp_disabled()
        {
            Self::start_tcp(server, host).await
        } else {
            Self::start_udp(server, host).await
        }
    }

    async fn handle_request_relay(&self, rr: RequestRelay, server: ServerPtr) -> ResultType<()> {
        if let Err(err) = self.check_relay_request(&rr, Instant::now()) {
            hbb_common::throttled_log!(PUNCH_LOG_INTERVAL, warn, "Ignored relay request: {}", err);
            return Ok(());
        }
        let addr = AddrMangle::decode(&rr.socket_addr);
        let last = *LAST_RELAY_MSG.lock().await;
        *LAST_RELAY_MSG.lock().await = (addr, Instant::now());
        // skip duplicate relay request messages
        if last.0 == addr && last.1.elapsed().as_millis() < 100 {
            return Ok(());
        }
        let meta = connection_meta(
            rr.control_permissions.into_option(),
            rr.controlled_context.into_option(),
        );

        self.create_relay(
            rr.socket_addr.into(),
            rr.relay_server,
            rr.uuid,
            server,
            rr.secure,
            false,
            Default::default(),
            String::new(),
            meta,
        )
        .await
    }

    async fn create_relay(
        &self,
        socket_addr: Vec<u8>,
        relay_server: String,
        uuid: String,
        server: ServerPtr,
        secure: bool,
        initiate: bool,
        socket_addr_v6: bytes::Bytes,
        webrtc_sdp_answer: String,
        meta: ConnectionMeta,
    ) -> ResultType<()> {
        let peer_addr = AddrMangle::decode(&socket_addr);
        log::info!(
            "create_relay requested from {:?}, relay_server: {}, uuid: {}, secure: {}",
            peer_addr,
            relay_server,
            uuid,
            secure,
        );

        let mut socket = connect_tcp_direct(&*self.host, CONNECT_TIMEOUT).await?;
        // A relay response carrying an answer carries this machine's ICE candidates with it, so
        // that half goes out only on an encrypted channel. A server that does not complete the
        // exchange loses the answer, not the relay: the response goes without it, on a fresh
        // socket since the failed exchange may have consumed a message on this one, and the
        // controller falls back to its other transports.
        let mut webrtc_sdp_answer = webrtc_sdp_answer;
        if !webrtc_sdp_answer.is_empty() {
            let key = crate::get_key(true).await;
            if let Err(err) = crate::secure_tcp_required(&mut socket, &key).await {
                log::warn!("relaying without the WebRTC answer, it cannot be encrypted: {err}");
                webrtc_sdp_answer = String::new();
                socket = connect_tcp_direct(&*self.host, CONNECT_TIMEOUT).await?;
            }
        }

        let mut msg_out = Message::new();
        let mut rr = RelayResponse {
            socket_addr: socket_addr.into(),
            version: crate::VERSION.to_owned(),
            socket_addr_v6,
            webrtc_sdp_answer,
            ..Default::default()
        };
        if initiate {
            rr.uuid = uuid.clone();
            rr.relay_server = relay_server.clone();
            rr.set_id(Config::get_id());
        }
        msg_out.set_relay_response(rr);
        socket.send(&msg_out).await?;
        #[cfg(windows)]
        if crate::common::has_local_tun_proxy_ipv4() && !Config::is_proxy() {
            create_relay_connection_direct(
                server,
                relay_server,
                uuid,
                peer_addr,
                secure,
                is_ipv4(&self.addr),
                meta,
            )
            .await;
            return Ok(());
        }
        crate::create_relay_connection(
            server,
            relay_server,
            uuid,
            peer_addr,
            secure,
            is_ipv4(&self.addr),
            meta,
        )
        .await;
        Ok(())
    }

    async fn handle_intranet(&self, fla: FetchLocalAddr, server: ServerPtr) -> ResultType<()> {
        let addr = AddrMangle::decode(&fla.socket_addr);
        let last = *LAST_MSG.lock().await;
        *LAST_MSG.lock().await = (addr, Instant::now());
        // skip duplicate punch hole messages
        if last.0 == addr && last.1.elapsed().as_millis() < 100 {
            return Ok(());
        }
        let peer_addr_v6 = hbb_common::AddrMangle::decode(&fla.socket_addr_v6);
        let relay_server = self.get_relay_server(fla.relay_server.clone());
        remember_reported_relay(&relay_server, Instant::now());
        let relay = use_ws() || Config::is_proxy();
        let mut socket_addr_v6 = Default::default();
        let meta = connection_meta(
            fla.control_permissions.clone().into_option(),
            fla.controlled_context.clone().into_option(),
        );
        if peer_addr_v6.port() > 0 && !relay {
            socket_addr_v6 = start_ipv6(
                peer_addr_v6,
                addr,
                server.clone(),
                meta.clone(),
                UDP_PUNCHES.take(),
            )
            .await;
        }
        if is_ipv4(&self.addr) && !relay && !config::is_disable_tcp_listen() {
            if let Err(err) = self
                .handle_intranet_(
                    fla.clone(),
                    server.clone(),
                    relay_server.clone(),
                    socket_addr_v6.clone(),
                    meta.clone(),
                )
                .await
            {
                log::debug!("Failed to handle intranet: {:?}, will try relay", err);
            } else {
                return Ok(());
            }
        }
        let uuid = Uuid::new_v4().to_string();
        self.create_relay(
            fla.socket_addr.into(),
            relay_server,
            uuid,
            server,
            true,
            true,
            socket_addr_v6,
            String::new(),
            meta,
        )
        .await
    }

    async fn handle_intranet_(
        &self,
        fla: FetchLocalAddr,
        server: ServerPtr,
        relay_server: String,
        socket_addr_v6: bytes::Bytes,
        meta: ConnectionMeta,
    ) -> ResultType<()> {
        let peer_addr = AddrMangle::decode(&fla.socket_addr);
        log::debug!("Handle intranet from {:?}", peer_addr);
        // The listen this opens waits for the peer like a TCP punch and is declined like one; the
        // caller then relays, as it does when the listen fails for any other reason.
        let Some(slot) = TCP_PUNCHES.take() else {
            hbb_common::throttled_log!(
                PUNCH_LOG_INTERVAL,
                warn,
                "declined a LAN listen: {} TCP punches already in flight",
                TCP_PUNCHES.max
            );
            bail!("no place among the punches in flight");
        };
        let mut socket = connect_tcp_direct(&*self.host, CONNECT_TIMEOUT).await?;
        let local_addr = socket.local_addr();
        // we saw invalid local_addr while using proxy, local_addr.ip() == "::1"
        let local_addr: SocketAddr =
            format!("{}:{}", local_addr.ip(), local_addr.port()).parse()?;
        let mut msg_out = Message::new();
        msg_out.set_local_addr(LocalAddr {
            id: Config::get_id(),
            socket_addr: AddrMangle::encode(peer_addr).into(),
            local_addr: AddrMangle::encode(local_addr).into(),
            relay_server,
            version: crate::VERSION.to_owned(),
            socket_addr_v6,
            ..Default::default()
        });
        let bytes = msg_out.write_to_bytes()?;
        socket.send_raw(bytes).await?;
        crate::accept_connection(server.clone(), socket, peer_addr, true, meta, slot).await;
        Ok(())
    }

    /// Build the WebRTC answerer for a punch-hole offer and return the SDP answer that rides in
    /// the punch reply (PunchHoleSent / RelayResponse).
    ///
    /// Awaited inline on the punch-reply path, which only holds because everything here is local
    /// (pc + keygen + SDP; trickle means the answer carries no candidates). Keep network I/O out
    /// — connection setup belongs in the detached task below.
    async fn spawn_webrtc_answerer(
        &self,
        ph: &PunchHole,
        relay_only_ice: bool,
        server: ServerPtr,
        peer_addr: SocketAddr,
        meta: ConnectionMeta,
    ) -> ResultType<String> {
        let Some(slot) = AnswererSlot::take() else {
            hbb_common::throttled_log!(
                ICE_LOG_INTERVAL,
                warn,
                "declined a WebRTC offer: {} answerers already in flight",
                MAX_WEBRTC_ANSWERERS
            );
            return Ok(String::new());
        };
        let mut stream =
            WebRTCStream::new(&ph.webrtc_sdp_offer, relay_only_ice, CONNECT_TIMEOUT).await?;
        let answer = stream.local_endpoint().to_owned();
        let session_key = stream.session_key().to_owned();
        let return_route = ph.socket_addr.clone();

        // A duplicate PunchHole (the offerer re-sends the same request across punch attempts)
        // resolves to the SESSIONS-cached stream. `take_local_ice_rx` yields the receiver
        // exactly once per stream instance, so `None` here means an answerer was already
        // spawned for this offer: return the (identical) cached answer without spawning a
        // second connect task. Otherwise two `create_tcp_connection` tasks would detach and
        // read the same data channel, interleaving the handshake and corrupting the session.
        let Some(mut local_ice_rx) = stream.take_local_ice_rx() else {
            return Ok(answer);
        };

        // Bounded: how many candidates arrive is the sender's choice, while draining one costs a
        // JSON parse and the ICE agent's lock, so an unbounded queue lets whoever can reach this
        // session's route grow it without limit inside a long-lived service process. A full queue
        // drops the newest candidate, and the controller re-sends it once — the digests beside the
        // sender are what keep that re-send from spending a slot of its own.
        let (remote_ice_tx, mut remote_ice_rx) = mpsc::channel::<String>(MAX_PENDING_REMOTE_ICE);
        let own_ice_tx = remote_ice_tx.clone();
        WEBRTC_ICE_TXS
            .lock()
            .await
            .insert(session_key.clone(), IceRoute::new(remote_ice_tx));

        let stream_for_remote_ice = stream.clone();
        tokio::spawn(async move {
            while let Some(candidate) = remote_ice_rx.recv().await {
                if let Err(err) = stream_for_remote_ice.add_remote_ice_candidate(&candidate).await
                {
                    if let Some(n) = REJECTED_REMOTE_ICE_LOG.due() {
                        log::warn!(
                            "failed to add {} remote WebRTC ICE candidate(s), last: {}",
                            n,
                            err
                        );
                    }
                }
            }
        });

        {
            let host = self.host.clone();
            let socket_addr = return_route.clone();
            let session_key_for_ice = session_key.clone();
            tokio::spawn(async move {
                // Candidates ride a dedicated TCP connection to the rendezvous server, like
                // the answer, NOT the mediator channel: that channel is UDP in the default
                // setup, and target deployments front hbbs with websocket/TCP only, where
                // its UDP port is unreachable. The server keeps candidate-carrying TCP
                // connections open, so one lazily-opened connection serves the whole
                // trickle, and TCP reliability replaces the old 400ms duplicate re-send
                // (the controller keeps its own re-send for the server->peer UDP downlink).
                let mut conn = None;
                let key = crate::get_key(true).await;
                while let Some(candidate) = local_ice_rx.recv().await {
                    let mut msg = Message::new();
                    msg.set_ice_candidate(IceCandidate {
                        socket_addr: socket_addr.clone(),
                        session_key: session_key_for_ice.clone(),
                        candidate,
                        ..Default::default()
                    });
                    // One reconnect attempt per candidate: the first send after an hbbs
                    // restart or an idle-killed connection fails on the stale stream.
                    for _ in 0..2 {
                        if conn.is_none() {
                            match connect_tcp_direct(&*host, CONNECT_TIMEOUT).await {
                                Ok(mut s) => {
                                    // Candidates are every interface address of this machine:
                                    // sent only on a channel that is actually encrypted, else
                                    // this WebRTC attempt goes without them.
                                    if let Err(err) = crate::secure_tcp_required(&mut s, &key).await
                                    {
                                        log::warn!(
                                            "failed to secure the WebRTC ICE candidate connection: {}",
                                            err
                                        );
                                        break;
                                    }
                                    conn = Some(s);
                                }
                                Err(err) => {
                                    log::warn!(
                                        "failed to connect for WebRTC ICE candidate: {}",
                                        err
                                    );
                                    break;
                                }
                            }
                        }
                        if let Some(s) = conn.as_mut() {
                            match s.send(&msg).await {
                                Ok(()) => break,
                                Err(err) => {
                                    log::debug!(
                                        "WebRTC ICE candidate send failed, reconnecting: {}",
                                        err
                                    );
                                    conn = None;
                                }
                            }
                        }
                    }
                }
            });
        }

        let session_key_for_cleanup = session_key.clone();
        tokio::spawn(async move {
            let result = stream.wait_connected(CONNECT_TIMEOUT).await;
            // Only evict our own route. The key is the offer's DTLS fingerprint, identical across
            // the controller's punch retries, so a retry that built a fresh answerer has already
            // replaced this entry — removing it blindly would delete the live session's sender and
            // leave it receiving no candidates at all.
            {
                let mut txs = WEBRTC_ICE_TXS.lock().await;
                if txs
                    .get(&session_key_for_cleanup)
                    .is_some_and(|route| route.is_same_channel(&own_ice_tx))
                {
                    txs.remove(&session_key_for_cleanup);
                }
            }
            if let Err(err) = result {
                log::warn!("webrtc wait_connected failed: {}", err);
                // Release the pc now rather than waiting for the ICE agent to time out into a
                // terminal state (~30s); this also drops the SESSIONS entry promptly. The slot
                // goes with it and comes back when the teardown has finished, not when this task
                // gives up on the offer: what it stands for is a peer connection built for an
                // unauthenticated offer, and one that will not die still costs what it costs.
                // `pc.close()` has no timeout of its own, so were the slot freed here a teardown
                // that never finished would leave the pcs to pile up unbounded, with the count
                // reading zero. Detached, the wait is on WEBRTC_RT, which owns the pc, and not on
                // this task.
                stream.close_detached_with(slot);
                return;
            }
            // The channel is open: from here the session is a connection like any other, and the
            // connection layer's own limits apply to it.
            drop(slot);
            // create_tcp_connection takes ownership of the stream; keep a handle to close the pc
            // once the session returns. It runs the whole session and returns Ok on normal end,
            // Err on setup failure — either way the pc must be closed, else it lingers forever in
            // SESSIONS (its state handler only fires on a terminal ICE state, which a cleanly
            // closed session may never reach) leaking the pc, channels, and socket fds.
            let stream_for_cleanup = stream.clone();
            if let Err(err) = crate::server::create_tcp_connection(
                server,
                Stream::WebRTC(stream),
                peer_addr,
                true,
                meta,
            )
            .await
            {
                log::warn!("failed to create WebRTC server connection: {}", err);
            }
            stream_for_cleanup.close().await;
        });

        Ok(answer)
    }

    async fn handle_punch_hole(&self, ph: PunchHole, server: ServerPtr) -> ResultType<()> {
        let mut peer_addr = AddrMangle::decode(&ph.socket_addr);
        let last = *LAST_MSG.lock().await;
        *LAST_MSG.lock().await = (peer_addr, Instant::now());
        // skip duplicate punch hole messages
        if last.0 == peer_addr && last.1.elapsed().as_millis() < 100 {
            return Ok(());
        }
        let peer_addr_v6 = hbb_common::AddrMangle::decode(&ph.socket_addr_v6);
        let local_proxy = use_ws() || Config::is_proxy();
        let relay = local_proxy || ph.force_relay;
        let mut socket_addr_v6 = Default::default();
        let meta = connection_meta(
            ph.control_permissions.clone().into_option(),
            ph.controlled_context.clone().into_option(),
        );
        // The controller's force_relay alone does not say whether ICE must be Relay-only; its
        // offer envelope does. `ice_policy: "all"` means the relay was forced by the transport
        // (ws), so answer with full ICE and let a direct pair form.
        let webrtc_relay_only =
            ph.force_relay && !WebRTCStream::endpoint_declares_all_ice(&ph.webrtc_sdp_offer);
        // No enable-webrtc check here: it is LocalConfig, which the UI process writes and never
        // syncs over IPC, so this (server) process would read the private-server default of "N"
        // and refuse to answer in exactly the self-hosted deployments the transport is for.
        // A proxy still rules it out — ICE would bypass it and leak the real IP.
        let webrtc_viable = !ph.webrtc_sdp_offer.is_empty()
            && !Config::is_proxy()
            && (!webrtc_relay_only || WebRTCStream::has_turn_server());
        let webrtc_sdp_answer = if webrtc_viable {
            self.spawn_webrtc_answerer(
                &ph,
                webrtc_relay_only,
                server.clone(),
                peer_addr,
                meta.clone(),
            )
            .await
            .unwrap_or_else(|err| {
                log::warn!("failed to create WebRTC answer: {}", err);
                String::new()
            })
        } else {
            String::new()
        };
        // Whether the v4 legs relay is known here, and decides whether a v4 place is taken at
        // all: the relay branch below runs the whole session, and a place held across it would
        // let ordinary relay traffic use the pool up. The v6 punch is not relayed with them - a
        // symmetric NAT on v4 says nothing about v6 - and its place is taken after the v4 one,
        // or it could be the last and leave the punch the peer counts on with none.
        let v4_mode = decide_v4_punch_mode(
            ph.nat_type.enum_value(),
            Config::get_nat_type(),
            relay,
            ph.udp_port,
            config::is_disable_tcp_listen(),
            !ph.webrtc_sdp_offer.is_empty(),
        );
        let relay_v4 = v4_mode == V4PunchMode::Relay;
        let punch_udp = matches!(
            v4_mode,
            V4PunchMode::UdpNormal | V4PunchMode::UdpSymmetric | V4PunchMode::UdpSymmetricHost
        );
        let punch_tcp = v4_mode == V4PunchMode::Tcp;
        let punch_v6 = peer_addr_v6.port() > 0 && !relay;
        let (slot_udp, slot_v6) = UDP_PUNCHES.take_pair(punch_udp, punch_v6);
        let slot_tcp = punch_tcp.then(|| TCP_PUNCHES.take()).flatten();
        if punch_v6 {
            socket_addr_v6 = start_ipv6(
                peer_addr_v6,
                peer_addr,
                server.clone(),
                meta.clone(),
                slot_v6,
            )
            .await;
        }
        let relay_server = self.get_relay_server(ph.relay_server);
        remember_reported_relay(&relay_server, Instant::now());
        // for ensure, websocket go relay directly
        // A symmetric NAT relays the legacy transports but deliberately not WebRTC: the answer
        // built above rides along on the relay request, and ICE probes the candidate pairs rather
        // than trusting this classification, so a direct WebRTC pair can still form on a
        // connection this branch has already called relay-only. Do not gate the answerer on
        // nat_type to make the two agree.
        if relay_v4 {
            let uuid = Uuid::new_v4().to_string();
            return self
                .create_relay(
                    ph.socket_addr.into(),
                    relay_server,
                    uuid,
                    server,
                    true,
                    true,
                    socket_addr_v6.clone(),
                    webrtc_sdp_answer.clone(),
                    meta,
                )
                .await;
        }
        use hbb_common::protobuf::Enum;
        let nat_type = NatType::from_i32(Config::get_nat_type()).unwrap_or(NatType::UNKNOWN_NAT);
        let msg_punch = PunchHoleSent {
            socket_addr: ph.socket_addr,
            id: Config::get_id(),
            relay_server,
            nat_type: nat_type.into(),
            version: crate::VERSION.to_owned(),
            socket_addr_v6,
            webrtc_sdp_answer,
            ..Default::default()
        };
        match v4_mode {
            V4PunchMode::UdpSymmetric => {
                peer_addr.set_port(ph.udp_port as u16);
                self.punch_udp_hole_symmetric(peer_addr, server, msg_punch, meta, slot_udp)
                    .await?;
                return Ok(());
            }
            V4PunchMode::UdpSymmetricHost => {
                peer_addr.set_port(ph.udp_port as u16);
                self.punch_udp_hole_symmetric_host(peer_addr, server, msg_punch, meta, slot_udp)
                    .await?;
                return Ok(());
            }
            V4PunchMode::UdpNormal => {
                peer_addr.set_port(ph.udp_port as u16);
                self.punch_udp_hole(peer_addr, server, msg_punch, meta, slot_udp)
                    .await?;
                return Ok(());
            }
            _ => {}
        }
        if !ph.webrtc_sdp_offer.is_empty() {
            // Return the answer over its own short-lived TCP connection rather than the mediator
            // channel: that channel is UDP by default, and hbbs applies UDP-punch semantics
            // (source-address observation) to a PunchHoleSent that arrives on it. No TCP punch
            // is made — the controller keeps its request socket for trickled ICE.
            let mut msg_out = Message::new();
            msg_out.set_punch_hole_sent(msg_punch);
            let mut socket = connect_tcp_direct(&*self.host, CONNECT_TIMEOUT).await?;
            // The answer goes out only on a channel that is actually encrypted; otherwise this
            // WebRTC attempt is abandoned and the controller falls back to its other transports.
            crate::secure_tcp_required(&mut socket, &crate::get_key(true).await).await?;
            socket.send(&msg_out).await?;
            return Ok(());
        }
        log::debug!("Punch tcp hole to {:?}", peer_addr);
        let mut socket = {
            let socket = connect_tcp_direct(&*self.host, CONNECT_TIMEOUT).await?;
            let local_addr = socket.local_addr();
            // key important here for punch hole to tell my gateway incoming peer is safe.
            // Awaited rather than spawned so the mapping exists before `PunchHoleSent` goes out;
            // `local_addr` itself is shared, not exclusive - every socket here binds it with the
            // reuse flags `new_socket` sets.
            allow_err!(socket_client::connect_tcp_local(peer_addr, Some(local_addr), 30).await);
            socket
        };
        let mut msg_out = Message::new();
        msg_out.set_punch_hole_sent(msg_punch);
        let bytes = msg_out.write_to_bytes()?;
        socket.send_raw(bytes).await?;
        let local_addr = socket.local_addr();
        // The listener inside takes this address over, so the mediator's socket goes first.
        drop(socket);
        // The reply went out above: declined is the listen alone, so the controller's TCP attempt
        // meets nothing and its v6 one goes on.
        let Some(slot) = slot_tcp else {
            hbb_common::throttled_log!(
                PUNCH_LOG_INTERVAL,
                warn,
                "declined a TCP punch: {} TCP punches already in flight",
                TCP_PUNCHES.max
            );
            return Ok(());
        };
        punch_tcp_until_connected(server, peer_addr, local_addr, meta, slot).await;
        Ok(())
    }

    async fn punch_udp_hole(
        &self,
        peer_addr: SocketAddr,
        server: ServerPtr,
        msg_punch: PunchHoleSent,
        meta: ConnectionMeta,
        slot: Option<PunchSlot>,
    ) -> ResultType<()> {
        let mut msg_out = Message::new();
        msg_out.set_punch_hole_sent(msg_punch);
        let (socket, addr) = new_direct_udp_for_direct(&self.host).await?;
        let data = msg_out.write_to_bytes()?;
        socket.send_to(&data, addr).await?;
        // The reply is out, and with it the answer and the v6 address: declined is the listen
        // alone, and the socket goes at once - a declined request is not worth one kept for its
        // resends, and the controller re-asks on its own. Its v4 attempt at a mapping that no
        // longer answers fails on its own while its other transports go on.
        let Some(slot) = slot else {
            hbb_common::throttled_log!(
                PUNCH_LOG_INTERVAL,
                warn,
                "declined a UDP punch: {} UDP punches already in flight",
                UDP_PUNCHES.max
            );
            return Ok(());
        };
        let socket_cloned = socket.clone();
        tokio::spawn(async move {
            for _ in 0..2 {
                let tm = (hbb_common::time_based_rand() % 20 + 10) as f32 / 1000.;
                hbb_common::sleep(tm).await;
                socket.send_to(&data, addr).await.ok();
            }
        });
        udp_nat_listen(
            socket_cloned.clone(),
            peer_addr,
            peer_addr,
            server,
            meta,
            slot,
        )
        .await?;
        Ok(())
    }

    async fn punch_udp_hole_symmetric(
        &self,
        peer_addr: SocketAddr,
        server: ServerPtr,
        msg_punch: PunchHoleSent,
        meta: ConnectionMeta,
        slot: Option<PunchSlot>,
    ) -> ResultType<()> {
        let mut msg_out = Message::new();
        msg_out.set_punch_hole_sent(msg_punch);
        let (socket, addr) = new_direct_udp_for_direct(&self.host).await?;
        let data = msg_out.write_to_bytes()?;
        socket.send_to(&data, addr).await?;
        let Some(slot) = slot else {
            hbb_common::throttled_log!(
                PUNCH_LOG_INTERVAL,
                warn,
                "declined a symmetric UDP punch: {} UDP punches already in flight",
                UDP_PUNCHES.max
            );
            return Ok(());
        };
        let socket_for_resend = socket.clone();
        let (stop_tx, mut stop_rx) = oneshot::channel::<()>();
        tokio::spawn(async move {
            for _ in 0..2 {
                let tm = (hbb_common::time_based_rand() % 20 + 10) as f32 / 1000.;
                tokio::select! {
                    _ = &mut stop_rx => break,
                    _ = hbb_common::sleep(tm) => {}
                }
                if stop_rx.try_recv().is_ok() {
                    break;
                }
                socket_for_resend.send_to(&data, addr).await.ok();
            }
        });
        let res = udp_nat_listen_symmetric(
            socket,
            peer_addr,
            peer_addr,
            server,
            meta,
            slot,
        )
        .await;
        let _ = stop_tx.send(());
        if let Err(err) = res {
            log::debug!("Symmetric UDP punch did not complete for {}: {}", peer_addr, err);
        }
        Ok(())
    }

    async fn punch_udp_hole_symmetric_host(
        &self,
        peer_addr: SocketAddr,
        server: ServerPtr,
        msg_punch: PunchHoleSent,
        meta: ConnectionMeta,
        slot: Option<PunchSlot>,
    ) -> ResultType<()> {
        let mut msg_out = Message::new();
        msg_out.set_punch_hole_sent(msg_punch);
        let (socket, addr) = new_direct_udp_for_direct(&self.host).await?;
        let data = msg_out.write_to_bytes()?;
        socket.send_to(&data, addr).await?;
        let Some(slot) = slot else {
            hbb_common::throttled_log!(
                PUNCH_LOG_INTERVAL,
                warn,
                "declined a symmetric-host UDP punch: {} UDP punches already in flight",
                UDP_PUNCHES.max
            );
            return Ok(());
        };
        let socket_for_resend = socket.clone();
        let (stop_tx, mut stop_rx) = oneshot::channel::<()>();
        tokio::spawn(async move {
            for _ in 0..2 {
                let tm = (hbb_common::time_based_rand() % 20 + 10) as f32 / 1000.;
                tokio::select! {
                    _ = &mut stop_rx => break,
                    _ = hbb_common::sleep(tm) => {}
                }
                if stop_rx.try_recv().is_ok() {
                    break;
                }
                socket_for_resend.send_to(&data, addr).await.ok();
            }
        });
        let tm = Instant::now();
        let res = udp_nat_accept_symmetric_host(
            socket.clone(),
            peer_addr,
            SYMMETRIC_LISTEN_TIMEOUT.as_millis() as u64,
        )
        .await;
        let _ = stop_tx.send(());
        match res {
            Ok(stream) => {
                drop(slot);
                if let Err(err) =
                    crate::server::create_tcp_connection(server, stream.1, peer_addr, true, meta)
                        .await
                {
                    log::debug!(
                        "Symmetric-host UDP punch session setup failed for {}: {}",
                        peer_addr,
                        err
                    );
                }
            }
            Err(err) => {
                log::debug!(
                    "Stop symmetric-host UDP listening on {:?} for remote {} with KCP, {:?} elapsed: {}",
                    socket.local_addr(),
                    peer_addr,
                    tm.elapsed(),
                    err
                );
            }
        }
        Ok(())
    }

    async fn register_pk(&mut self, socket: Sink<'_>) -> ResultType<()> {
        // Throttle register_pk when the device is awaiting deployment: server
        // already told us we're not in its db; sending more often than every
        // DEPLOY_RETRY_INTERVAL ms is wasted traffic until the operator runs
        // `rustdesk --deploy --token <api_token>`.
        if NEEDS_DEPLOY.load(Ordering::SeqCst) {
            let mut last = LAST_NOT_DEPLOYED_REGISTER.lock().await;
            if let Some(t) = *last {
                if (t.elapsed().as_millis() as i64) < DEPLOY_RETRY_INTERVAL {
                    return Ok(());
                }
            }
            *last = Some(Instant::now());
        } else {
            *LAST_NOT_DEPLOYED_REGISTER.lock().await = None;
        }
        let mut msg_out = Message::new();
        let pk = Config::get_key_pair().1;
        let uuid = hbb_common::get_uuid();
        let id = Config::get_id();
        msg_out.set_register_pk(RegisterPk {
            id,
            uuid: uuid.into(),
            pk: pk.into(),
            no_register_device: Config::no_register_device(),
            ..Default::default()
        });
        socket.send(&msg_out).await?;
        SENT_REGISTER_PK.store(true, Ordering::SeqCst);
        Ok(())
    }

    async fn handle_uuid_mismatch(&mut self, socket: Sink<'_>) -> ResultType<()> {
        {
            let mut solving = SOLVING_PK_MISMATCH.lock().await;
            if solving.is_empty() || *solving == self.host {
                log::info!("UUID_MISMATCH received from {}", self.host);
                Config::set_key_confirmed(false);
                Config::update_id();
                *solving = self.host.clone();
            } else {
                return Ok(());
            }
        }
        self.register_pk(socket).await
    }

    async fn register_peer(&mut self, socket: Sink<'_>) -> ResultType<()> {
        let solving = SOLVING_PK_MISMATCH.lock().await;
        if !(solving.is_empty() || *solving == self.host) {
            return Ok(());
        }
        drop(solving);
        if !Config::get_key_confirmed() || !Config::get_host_key_confirmed(&self.host_prefix) {
            log::info!(
                "register_pk of {} due to key not confirmed",
                self.host_prefix
            );
            return self.register_pk(socket).await;
        }
        let id = Config::get_id();
        log::trace!(
            "Register my id {:?} to rendezvous server {:?}",
            id,
            self.addr,
        );
        let mut msg_out = Message::new();
        let serial = Config::get_serial();
        msg_out.set_register_peer(RegisterPeer {
            id,
            serial,
            ..Default::default()
        });
        socket.send(&msg_out).await?;
        Ok(())
    }

    fn get_relay_server(&self, provided_by_rendezvous_server: String) -> String {
        let mut relay_server = Config::get_option("relay-server");
        if relay_server.is_empty() {
            relay_server = provided_by_rendezvous_server;
        }
        if relay_server.is_empty() {
            relay_server = crate::increase_port(&self.host, 1);
        }
        relay_server
    }

    fn check_relay_request(&self, rr: &RequestRelay, now: Instant) -> ResultType<()> {
        crate::common::check_relay_uuid(&rr.uuid)?;
        if !is_reported_relay(&rr.relay_server, now)
            && check_port(&rr.relay_server, config::RELAY_PORT)
                != check_port(self.get_relay_server(String::new()), config::RELAY_PORT)
        {
            bail!(
                "relay server {:?} was not offered by this peer",
                rr.relay_server
            );
        }
        Ok(())
    }
}

fn get_direct_port() -> i32 {
    crate::common::get_direct_port()
}

#[cfg(windows)]
async fn create_relay_connection_direct(
    server: ServerPtr,
    relay_server: String,
    uuid: String,
    peer_addr: SocketAddr,
    secure: bool,
    ipv4: bool,
    meta: ConnectionMeta,
) {
    let run = async {
        let relay_server = check_port(relay_server, config::RELAY_PORT);
        let mut stream = connect_tcp_direct(
            socket_client::ipv4_to_ipv6(relay_server, ipv4),
            CONNECT_TIMEOUT,
        )
        .await?;
        let mut msg_out = RendezvousMessage::new();
        let licence_key = crate::get_key(true).await;
        msg_out.set_request_relay(RequestRelay {
            licence_key,
            uuid: uuid.clone(),
            ..Default::default()
        });
        stream.send(&msg_out).await?;
        crate::server::create_tcp_connection(server, stream, peer_addr, secure, meta).await?;
        Ok::<(), anyhow::Error>(())
    };
    if let Err(err) = run.await {
        log::error!(
            "Failed to create relay connection for {} with uuid {}: {}",
            peer_addr,
            uuid,
            err
        );
    }
}

async fn direct_server(server: ServerPtr) {
    let mut listener = None;
    let mut port = 0;
    loop {
        let disabled = !option2bool(
            OPTION_DIRECT_SERVER,
            &Config::get_option(OPTION_DIRECT_SERVER),
        ) || option2bool("stop-service", &Config::get_option("stop-service"));
        if !disabled && listener.is_none() {
            port = get_direct_port();
            match hbb_common::tcp::listen_any(port as _).await {
                Ok(l) => {
                    listener = Some(l);
                    log::info!(
                        "Direct server listening on: {:?}",
                        listener.as_ref().map(|l| l.local_addr())
                    );
                }
                Err(err) => {
                    // to-do: pass to ui
                    log::error!(
                        "Failed to start direct server on port: {}, error: {}",
                        port,
                        err
                    );
                    sleep(2.).await;
                    continue;
                }
            }
        }
        if let Some(l) = listener.as_mut() {
            if disabled || port != get_direct_port() {
                log::info!("Exit direct access listen");
                listener = None;
                continue;
            }
            if let Ok(Ok((stream, addr))) = hbb_common::timeout(1000, l.accept()).await {
                stream.set_nodelay(true).ok();
                log::info!("direct access from {}", addr);
                let local_addr = stream
                    .local_addr()
                    .unwrap_or(Config::get_any_listen_addr(true));
                let server = server.clone();
                tokio::spawn(async move {
                    allow_err!(
                        crate::server::create_tcp_connection(
                            server,
                            hbb_common::Stream::from(stream, local_addr),
                            addr,
                            false,
                            ConnectionMeta::default(), // Direct connections don't have server-side user context.
                        )
                        .await
                    );
                });
            } else {
                sleep(0.1).await;
            }
        } else {
            sleep(1.).await;
        }
    }
}

fn desired_tailscale_direct_addr(
    direct_server_enabled: bool,
    stop_service: bool,
    tailscale_ip: Option<Ipv4Addr>,
    port: i32,
) -> Option<SocketAddr> {
    if direct_server_enabled || stop_service {
        return None;
    }
    let ts_ip = tailscale_ip?;
    let port = u16::try_from(port).unwrap_or(hbb_common::config::edition::DIRECT_PORT);
    if port == 0 {
        return None;
    }
    Some(SocketAddr::new(IpAddr::V4(ts_ip), port))
}

async fn tailscale_direct_server(server: ServerPtr) {
    const CHECK_INTERVAL: Duration = Duration::from_secs(3);
    let mut listener: Option<(TcpListener, SocketAddr)> = None;
    let mut last_check: Option<Instant> = None;

    loop {
        if last_check.map_or(true, |t| t.elapsed() >= CHECK_INTERVAL) {
            last_check = Some(Instant::now());
            let direct_enabled = option2bool(
                OPTION_DIRECT_SERVER,
                &Config::get_option(OPTION_DIRECT_SERVER),
            );
            let stop_service = option2bool("stop-service", &Config::get_option("stop-service"));
            let ts_ip = if !direct_enabled && !stop_service {
                crate::common::detect_local_tailscale_ipv4()
            } else {
                None
            };
            let desired_addr =
                desired_tailscale_direct_addr(direct_enabled, stop_service, ts_ip, get_direct_port());

            if listener.as_ref().map(|(_, addr)| *addr) != desired_addr {
                if listener.take().is_some() {
                    log::info!("Exit tailscale direct access listen");
                }
                if let Some(bind_addr) = desired_addr {
                    match TcpListener::bind(bind_addr).await {
                        Ok(l) => {
                            log::info!("Tailscale direct server listening on: {}", bind_addr);
                            listener = Some((l, bind_addr));
                        }
                        Err(err) => {
                            log::warn!(
                                "Failed to start tailscale direct server on {}: {}",
                                bind_addr,
                                err
                            );
                        }
                    }
                }
            }
        }

        if let Some((ref mut l, bind_addr)) = listener {
            let wait_dur = last_check
                .map(|t| CHECK_INTERVAL.saturating_sub(t.elapsed()))
                .unwrap_or(CHECK_INTERVAL);
            select! {
                res = l.accept() => {
                    match res {
                        Ok((stream, addr)) => {
                            stream.set_nodelay(true).ok();
                            log::info!("tailscale direct access from {}", addr);
                            let local_addr = stream.local_addr().unwrap_or(bind_addr);
                            let server = server.clone();
                            tokio::spawn(async move {
                                allow_err!(
                                    crate::server::create_tcp_connection(
                                        server,
                                        Stream::from(stream, local_addr),
                                        addr,
                                        true,
                                        ConnectionMeta::default(),
                                    )
                                    .await
                                );
                            });
                        }
                        Err(err) => {
                            log::warn!(
                                "Tailscale direct server accept error on {}: {}",
                                bind_addr,
                                err
                            );
                            listener = None;
                            sleep(1.).await;
                        }
                    }
                }
                _ = time::sleep(wait_dur) => {}
            }
        } else {
            sleep(CHECK_INTERVAL.as_secs_f32()).await;
        }
    }
}

enum Sink<'a> {
    Framed(&'a mut FramedSocket, &'a TargetAddr<'a>),
    Stream(&'a mut Stream),
}

impl Sink<'_> {
    async fn send(self, msg: &Message) -> ResultType<()> {
        match self {
            Sink::Framed(socket, addr) => socket.send(msg, addr.to_owned()).await,
            Sink::Stream(stream) => stream.send(msg).await,
        }
    }
}

async fn start_ipv6(
    peer_addr_v6: SocketAddr,
    peer_addr_v4: SocketAddr,
    server: ServerPtr,
    meta: ConnectionMeta,
    slot: Option<PunchSlot>,
) -> bytes::Bytes {
    // Declining leaves the v4 path to carry the connection, as it already does wherever this
    // machine has no public IPv6 address.
    let Some(slot) = slot else {
        hbb_common::throttled_log!(
            PUNCH_LOG_INTERVAL,
            warn,
            "declined an IPv6 punch: {} UDP punches already in flight",
            UDP_PUNCHES.max
        );
        return Default::default();
    };
    crate::test_ipv6().await;
    if let Some((socket, local_addr_v6)) = crate::get_ipv6_socket().await {
        let server = server.clone();
        tokio::spawn(async move {
            allow_err!(
                udp_nat_listen(
                    socket.clone(),
                    peer_addr_v6,
                    peer_addr_v4,
                    server,
                    meta,
                    slot
                )
                .await
            );
        });
        return local_addr_v6;
    }
    Default::default()
}

async fn udp_nat_listen(
    socket: Arc<tokio::net::UdpSocket>,
    peer_addr: SocketAddr,
    peer_addr_v4: SocketAddr,
    server: ServerPtr,
    meta: ConnectionMeta,
    slot: PunchSlot,
) -> ResultType<()> {
    let tm = Instant::now();
    let socket_cloned = socket.clone();
    let func = async {
        socket.connect(peer_addr).await?;
        let init_packet = crate::punch_udp(socket.clone(), true).await?;
        let stream = crate::kcp_stream::KcpStream::accept(
            socket,
            Duration::from_millis(CONNECT_TIMEOUT as _),
            init_packet,
        )
        .await?;
        // The KCP session is up: from here it is a connection like any other and the connection
        // layer's own limits apply to it, so the place goes back for the next punch.
        drop(slot);
        crate::server::create_tcp_connection(server, stream.1, peer_addr_v4, true, meta).await?;
        Ok(())
    };
    func.await.map_err(|e: anyhow::Error| {
        anyhow::anyhow!(
            "Stop listening on {:?} for remote {peer_addr} with KCP, {:?} elapsed: {e}",
            socket_cloned.local_addr(),
            tm.elapsed()
        )
    })?;
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum V4PunchMode {
    Relay,
    UdpNormal,
    UdpSymmetric,
    UdpSymmetricHost,
    Tcp,
    WebRtcOnly,
}

fn decide_v4_punch_mode(
    peer_nat_type: Result<NatType, i32>,
    my_nat_type: i32,
    relay: bool,
    udp_port: i32,
    disable_tcp_listen: bool,
    has_webrtc_offer: bool,
) -> V4PunchMode {
    if relay {
        V4PunchMode::Relay
    } else if peer_nat_type == Ok(NatType::SYMMETRIC)
        && my_nat_type == NatType::ASYMMETRIC as i32
        && udp_port > 0
    {
        V4PunchMode::UdpSymmetric
    } else if peer_nat_type == Ok(NatType::ASYMMETRIC)
        && my_nat_type == NatType::SYMMETRIC as i32
        && udp_port > 0
    {
        V4PunchMode::UdpSymmetricHost
    } else if peer_nat_type == Ok(NatType::SYMMETRIC)
        || my_nat_type == NatType::SYMMETRIC as i32
        || (disable_tcp_listen && udp_port <= 0)
    {
        V4PunchMode::Relay
    } else if udp_port > 0 {
        V4PunchMode::UdpNormal
    } else if has_webrtc_offer {
        V4PunchMode::WebRtcOnly
    } else {
        V4PunchMode::Tcp
    }
}

const SYMMETRIC_SEQ_BACK: u16 = 8;
const SYMMETRIC_SEQ_FORWARD: u16 = 128;
const SYMMETRIC_TIGHT_FORWARD: u16 = 16;
pub(crate) const SYMMETRIC_RANDOM_PROBE_COUNT: usize = 512;
const SYMMETRIC_PROBE_BATCH_SIZE: usize = 24;
const SYMMETRIC_PROBE_BATCH_INTERVAL: Duration = Duration::from_millis(20);
const SYMMETRIC_INITIAL_SWEEP_DELAY: Duration = Duration::from_millis(80);
const SYMMETRIC_SECOND_PASS_DELAY: Duration = Duration::from_millis(900);
const SYMMETRIC_LISTEN_TIMEOUT: Duration = Duration::from_millis(2600);
const SYMMETRIC_HOST_EXTRA_SOCKETS: usize = 127;
const MOBILE_SYMMETRIC_HOST_EXTRA_SOCKETS: usize = 31;
const SYMMETRIC_HOST_BATCH_SIZE: usize = 32;
const SYMMETRIC_HOST_BATCH_INTERVAL: Duration = Duration::from_millis(15);

fn symmetric_host_extra_sockets(is_mobile: bool) -> usize {
    if is_mobile {
        MOBILE_SYMMETRIC_HOST_EXTRA_SOCKETS
    } else {
        SYMMETRIC_HOST_EXTRA_SOCKETS
    }
}

fn interleave_ports(ports: &mut Vec<u16>, seq_ports: Vec<u16>, random_ports: &[u16]) {
    if seq_ports.is_empty() {
        ports.extend_from_slice(random_ports);
        return;
    }
    let per_seq = random_ports.len() / seq_ports.len();
    let rem = random_ports.len() % seq_ports.len();
    let mut rand_iter = random_ports.iter().copied();
    for (idx, seq_port) in seq_ports.into_iter().enumerate() {
        let count = per_seq + usize::from(idx < rem);
        ports.extend(rand_iter.by_ref().take(count));
        ports.push(seq_port);
    }
    ports.extend(rand_iter);
}

pub(crate) fn generate_symmetric_probe_ports(
    hint_port: u16,
    random_count: usize,
    seed: u64,
) -> Vec<u16> {
    const MIN_RAND_PORT: u64 = 1024;
    const RAND_SPAN: u64 = (u16::MAX as u64) - MIN_RAND_PORT + 1;

    let cap = 1 + SYMMETRIC_SEQ_BACK as usize + SYMMETRIC_SEQ_FORWARD as usize + random_count;
    let mut ports = Vec::with_capacity(cap);
    let mut seen = HashSet::with_capacity(cap);
    if hint_port >= 1 && seen.insert(hint_port) {
        ports.push(hint_port);
    }

    let mut tight_forward = Vec::with_capacity(SYMMETRIC_TIGHT_FORWARD as usize);
    for delta in 1..=SYMMETRIC_TIGHT_FORWARD {
        if let Some(p) = hint_port.checked_add(delta) {
            if p >= 1 && seen.insert(p) {
                tight_forward.push(p);
            }
        }
    }

    let mut other_seq = Vec::with_capacity(
        SYMMETRIC_SEQ_BACK as usize
            + (SYMMETRIC_SEQ_FORWARD.saturating_sub(SYMMETRIC_TIGHT_FORWARD)) as usize,
    );
    for delta in 1..=SYMMETRIC_SEQ_BACK {
        if let Some(p) = hint_port.checked_sub(delta) {
            if p >= 1 && seen.insert(p) {
                other_seq.push(p);
            }
        }
    }
    for delta in (SYMMETRIC_TIGHT_FORWARD + 1)..=SYMMETRIC_SEQ_FORWARD {
        if let Some(p) = hint_port.checked_add(delta) {
            if p >= 1 && seen.insert(p) {
                other_seq.push(p);
            }
        }
    }

    let mut state = seed ^ 0x9E37_79B9_7F4A_7C15;
    let max_random = random_count.min(RAND_SPAN as usize);
    let mut random_ports = Vec::with_capacity(max_random);
    let mut attempts = 0usize;
    let max_attempts = max_random.saturating_mul(16).max(1024);
    while random_ports.len() < max_random && attempts < max_attempts {
        attempts += 1;
        state = state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^= z >> 31;
        let port = (MIN_RAND_PORT + (z % RAND_SPAN)) as u16;
        if seen.insert(port) {
            random_ports.push(port);
        }
    }

    // Schedule tight forward (+1..+16) early in the first batch alongside random ports,
    // then interleave remaining sequential ports with the rest of the random ports.
    let first_batch_rand = if tight_forward.is_empty() {
        0
    } else {
        SYMMETRIC_PROBE_BATCH_SIZE
            .saturating_sub(tight_forward.len())
            .min(random_ports.len())
    };
    let (early_rand, rest_rand) = random_ports.split_at(first_batch_rand);
    interleave_ports(&mut ports, tight_forward, early_rand);
    interleave_ports(&mut ports, other_seq, rest_rand);

    ports
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SymmetricInbound {
    Ignore,
    PeerProbe(u64),
    HostAck,
}

fn classify_symmetric_inbound(
    src: SocketAddr,
    expected_ip: IpAddr,
    host_tid: u64,
    packet: &[u8],
) -> SymmetricInbound {
    if src.ip() != expected_ip || src.port() == 0 {
        return SymmetricInbound::Ignore;
    }
    if let Some(tid) = crate::common::parse_punch_probe(packet) {
        if tid != 0 && tid != host_tid {
            return SymmetricInbound::PeerProbe(tid);
        }
        return SymmetricInbound::Ignore;
    }
    if crate::common::parse_punch_ack(packet) == Some(host_tid) {
        return SymmetricInbound::HostAck;
    }
    SymmetricInbound::Ignore
}

async fn handle_symmetric_recv_error(
    err: &std::io::Error,
    recv_errors: &mut u32,
    consecutive_resets: &mut u32,
    context: &str,
) {
    *recv_errors += 1;
    if *recv_errors == 1 {
        log::debug!("{context} (treated as loss): {err}");
    }
    if err.kind() == std::io::ErrorKind::ConnectionReset {
        *consecutive_resets = consecutive_resets.wrapping_add(1);
        if *consecutive_resets % 16 == 0 {
            tokio::task::yield_now().await;
        }
    } else {
        *consecutive_resets = 0;
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
}

pub(crate) async fn symmetric_probe_learn_peer(
    socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    probe_ports: Vec<u16>,
    timeout: Duration,
) -> ResultType<(SocketAddr, Option<u64>, u64)> {
    let mut buf = [0u8; 1500];
    while socket.try_recv_from(&mut buf).is_ok() {}

    let host_tid = crate::common::next_punch_tid();
    let probe_pkt = crate::common::make_punch_probe(host_tid);
    let started = TokioInstant::now();
    let deadline = started + timeout;
    let mut cursor = 0usize;
    let mut second_pass_cursor = 0usize;
    let mut probes_sent = 0u32;
    let mut recv_errors = 0u32;
    let mut consecutive_resets = 0u32;
    let mut warned_foreign_ip_probe = false;

    let mut second_pass_ports = Vec::with_capacity(1 + SYMMETRIC_SEQ_FORWARD as usize);
    if peer_addr.port() >= 1 {
        second_pass_ports.push(peer_addr.port());
    }
    for delta in 1..=SYMMETRIC_SEQ_FORWARD {
        if let Some(p) = peer_addr.port().checked_add(delta) {
            if p >= 1 {
                second_pass_ports.push(p);
            }
        }
    }

    let local_addr = socket.local_addr().ok();

    // Send only probe_ports[0] at t=0, then listen during SYMMETRIC_INITIAL_SWEEP_DELAY before sweeping.
    if let Some(&hint_port) = probe_ports.first() {
        let target = SocketAddr::new(peer_addr.ip(), hint_port);
        if local_addr != Some(target) {
            let _ = socket.send_to(&probe_pkt, target).await;
            probes_sent += 1;
        }
        cursor = 1;
    }

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum SweepStage {
        Primary,
        WaitSecondPass,
        SecondPass,
        Done,
    }

    let second_pass_at = started + SYMMETRIC_SECOND_PASS_DELAY;
    let (mut stage, mut next_batch_at) = if cursor < probe_ports.len() {
        (SweepStage::Primary, started + SYMMETRIC_INITIAL_SWEEP_DELAY)
    } else if !second_pass_ports.is_empty() && second_pass_at < deadline {
        (SweepStage::WaitSecondPass, second_pass_at)
    } else {
        (SweepStage::Done, deadline)
    };

    let learned: (SocketAddr, Option<u64>) = loop {
        tokio::select! {
            _ = sleep_until(deadline) => {
                bail!(
                    "Symmetric UDP punch timed out after {:?} ({} probes sent, {} recv errors)",
                    started.elapsed(),
                    probes_sent,
                    recv_errors
                );
            }
            _ = async {
                if stage != SweepStage::Done {
                    sleep_until(next_batch_at).await;
                } else {
                    std::future::pending::<()>().await;
                }
            } => {
                match stage {
                    SweepStage::Primary => {
                        let end = (cursor + SYMMETRIC_PROBE_BATCH_SIZE).min(probe_ports.len());
                        for &port in &probe_ports[cursor..end] {
                            let target = SocketAddr::new(peer_addr.ip(), port);
                            if local_addr == Some(target) {
                                continue;
                            }
                            let _ = socket.send_to(&probe_pkt, target).await;
                            probes_sent += 1;
                        }
                        cursor = end;
                        if cursor < probe_ports.len() {
                            next_batch_at = TokioInstant::now() + SYMMETRIC_PROBE_BATCH_INTERVAL;
                        } else if !second_pass_ports.is_empty() && second_pass_at < deadline {
                            let now = TokioInstant::now();
                            if now >= second_pass_at {
                                stage = SweepStage::SecondPass;
                                next_batch_at = now;
                            } else {
                                stage = SweepStage::WaitSecondPass;
                                next_batch_at = second_pass_at;
                            }
                        } else {
                            stage = SweepStage::Done;
                        }
                    }
                    SweepStage::WaitSecondPass | SweepStage::SecondPass => {
                        let end = (second_pass_cursor + SYMMETRIC_PROBE_BATCH_SIZE)
                            .min(second_pass_ports.len());
                        for &port in &second_pass_ports[second_pass_cursor..end] {
                            let target = SocketAddr::new(peer_addr.ip(), port);
                            if local_addr == Some(target) {
                                continue;
                            }
                            let _ = socket.send_to(&probe_pkt, target).await;
                            probes_sent += 1;
                        }
                        second_pass_cursor = end;
                        if second_pass_cursor < second_pass_ports.len() {
                            stage = SweepStage::SecondPass;
                            next_batch_at = TokioInstant::now() + SYMMETRIC_PROBE_BATCH_INTERVAL;
                        } else {
                            stage = SweepStage::Done;
                        }
                    }
                    SweepStage::Done => {}
                }
            }
            res = socket.recv_from(&mut buf) => {
                match res {
                    Ok((n, src)) => {
                        consecutive_resets = 0;
                        match classify_symmetric_inbound(src, peer_addr.ip(), host_tid, &buf[..n]) {
                            SymmetricInbound::Ignore => {
                                if !warned_foreign_ip_probe
                                    && src.ip() != peer_addr.ip()
                                    && src.port() != 0
                                {
                                    if let Some(tid) = crate::common::parse_punch_probe(&buf[..n]) {
                                        if tid != 0 && tid != host_tid {
                                            warned_foreign_ip_probe = true;
                                            log::warn!(
                                                "Symmetric UDP punch ignored valid probe from foreign IP {} (expected {}), possible multi-IP CGNAT or split routing",
                                                src,
                                                peer_addr
                                            );
                                        }
                                    }
                                }
                            }
                            SymmetricInbound::PeerProbe(pt) => break (src, Some(pt)),
                            SymmetricInbound::HostAck => break (src, None),
                        }
                    }
                    Err(e) => {
                        handle_symmetric_recv_error(
                            &e,
                            &mut recv_errors,
                            &mut consecutive_resets,
                            "Symmetric UDP punch recv_from error",
                        )
                        .await;
                    }
                }
            }
        }
    };

    let (real_src, peer_tid) = learned;
    socket.connect(real_src).await?;
    log::info!(
        "Symmetric UDP punch learned peer addr {} (reported {})",
        real_src,
        peer_addr
    );
    Ok((real_src, peer_tid, host_tid))
}

pub(crate) async fn punch_udp_listen_symmetric(
    socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    probe_ports: Vec<u16>,
    timeout: Duration,
) -> ResultType<(SocketAddr, Option<bytes::BytesMut>)> {
    let started = TokioInstant::now();
    let deadline = started + timeout;
    let (real_src, peer_tid, host_tid) =
        symmetric_probe_learn_peer(socket.clone(), peer_addr, probe_ports, timeout).await?;

    let mut reply_pkt = match peer_tid {
        Some(pt) => crate::common::make_punch_ack(pt),
        None => crate::common::make_punch_probe(host_tid),
    };
    let _ = socket.send(&reply_pkt).await;

    let phase2_deadline = deadline.max(TokioInstant::now() + Duration::from_millis(1000));
    let mut resends_left = 2u8;
    let mut next_resend = TokioInstant::now() + Duration::from_millis(30);
    let min_kcp_len = crate::kcp_stream::KcpStream::min_packet_len();
    let mut buf = [0u8; 1500];
    let mut recv_errors = 0u32;
    let mut consecutive_resets = 0u32;

    loop {
        tokio::select! {
            _ = sleep_until(phase2_deadline) => {
                bail!(
                    "Symmetric UDP punch timed out waiting for KCP init packet from {} ({:?} elapsed)",
                    real_src,
                    started.elapsed()
                );
            }
            _ = async {
                if resends_left > 0 {
                    sleep_until(next_resend).await;
                } else {
                    std::future::pending::<()>().await;
                }
            } => {
                let _ = socket.send(&reply_pkt).await;
                resends_left -= 1;
                next_resend = TokioInstant::now() + Duration::from_millis(30);
            }
            res = socket.recv_from(&mut buf) => {
                match res {
                    Ok((n, src)) => {
                        consecutive_resets = 0;
                        if src != real_src {
                            continue;
                        }
                        let pkt = &buf[..n];
                        if let Some(pt) = crate::common::parse_punch_probe(pkt) {
                            if pt != 0 {
                                reply_pkt = crate::common::make_punch_ack(pt);
                                let _ = socket.send(&reply_pkt).await;
                            }
                            continue;
                        }
                        if crate::common::parse_punch_ack(pkt).is_some() {
                            continue;
                        }
                        if n >= min_kcp_len {
                            return Ok((real_src, Some(bytes::BytesMut::from(pkt))));
                        }
                    }
                    Err(e) => {
                        handle_symmetric_recv_error(
                            &e,
                            &mut recv_errors,
                            &mut consecutive_resets,
                            "Symmetric UDP punch phase 2 recv error",
                        )
                        .await;
                    }
                }
            }
        }
    }
}

pub(crate) async fn udp_nat_accept_symmetric_host(
    primary_socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    timeout_ms: u64,
) -> ResultType<(crate::kcp_stream::KcpStream, Stream)> {
    let extra = symmetric_host_extra_sockets(cfg!(any(
        target_os = "android",
        target_os = "ios"
    )));
    udp_nat_accept_symmetric_host_with_extra(primary_socket, peer_addr, timeout_ms, extra).await
}

const MAX_CONCURRENT_SYMMETRIC_PROBE_SOCKETS: usize = 256;
static ACTIVE_SYMMETRIC_PROBE_SOCKETS: AtomicUsize = AtomicUsize::new(0);

struct SymmetricProbeSocketGuard<'a> {
    counter: &'a AtomicUsize,
    reserved: usize,
}

impl<'a> SymmetricProbeSocketGuard<'a> {
    fn try_acquire(requested: usize) -> Option<Self> {
        Self::try_acquire_from(
            &ACTIVE_SYMMETRIC_PROBE_SOCKETS,
            MAX_CONCURRENT_SYMMETRIC_PROBE_SOCKETS,
            requested,
        )
    }

    fn try_acquire_from(counter: &'a AtomicUsize, limit: usize, requested: usize) -> Option<Self> {
        if requested == 0 {
            return Some(Self {
                counter,
                reserved: 0,
            });
        }
        let mut current = counter.load(Ordering::Relaxed);
        loop {
            let available = limit.saturating_sub(current);
            if available == 0 {
                return None;
            }
            let take = requested.min(available);
            match counter.compare_exchange_weak(
                current,
                current + take,
                Ordering::AcqRel,
                Ordering::Relaxed,
            ) {
                Ok(_) => {
                    return Some(Self {
                        counter,
                        reserved: take,
                    })
                }
                Err(actual) => current = actual,
            }
        }
    }

    fn count(&self) -> usize {
        self.reserved
    }

    fn shrink_to(&mut self, used: usize) {
        if used < self.reserved {
            let release = self.reserved - used;
            self.counter.fetch_sub(release, Ordering::AcqRel);
            self.reserved = used;
        }
    }
}

impl Drop for SymmetricProbeSocketGuard<'_> {
    fn drop(&mut self) {
        if self.reserved > 0 {
            self.counter.fetch_sub(self.reserved, Ordering::AcqRel);
        }
    }
}

async fn udp_nat_accept_symmetric_host_with_extra(
    primary_socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    timeout_ms: u64,
    extra_sockets: usize,
) -> ResultType<(crate::kcp_stream::KcpStream, Stream)> {
    let start = TokioInstant::now();
    let mut probe_guard = SymmetricProbeSocketGuard::try_acquire(extra_sockets);
    let reserved_extra = probe_guard
        .as_ref()
        .map_or(0, SymmetricProbeSocketGuard::count);
    if extra_sockets > 0 && reserved_extra == 0 {
        hbb_common::throttled_log!(
            PUNCH_LOG_INTERVAL,
            warn,
            "symmetric-host probe socket budget exhausted ({}), continuing with primary socket only",
            MAX_CONCURRENT_SYMMETRIC_PROBE_SOCKETS
        );
    }
    let mut sockets = Vec::with_capacity(1 + reserved_extra);
    let primary_family_matches = primary_socket
        .local_addr()
        .map(|local| local.is_ipv4() == peer_addr.is_ipv4())
        .unwrap_or(false);
    let (primary_res, extra_bound) = tokio::join!(
        async {
            if !primary_family_matches {
                log::debug!(
                    "Skipping primary UDP socket due to IP family mismatch with peer {}",
                    peer_addr
                );
                return None;
            }
            #[cfg(windows)]
            crate::common::disable_udp_connreset(&primary_socket);
            if let Err(err) = primary_socket.connect(peer_addr).await {
                log::debug!(
                    "Primary UDP socket connect to {} failed ({}), skipping primary socket",
                    peer_addr,
                    err
                );
                None
            } else {
                let mut flush = [0u8; 1500];
                while primary_socket.try_recv(&mut flush).is_ok() {}
                Some(primary_socket)
            }
        },
        crate::common::bind_direct_udp_probe_sockets_for_addr(peer_addr, reserved_extra)
    );
    if let Some(ref mut guard) = probe_guard {
        guard.shrink_to(extra_bound.len());
    }
    if let Some(primary) = primary_res {
        sockets.push(primary);
    }
    sockets.extend(extra_bound.into_iter().map(Arc::new));
    if sockets.is_empty() {
        bail!(
            "No UDP sockets available for symmetric-host punch to {}",
            peer_addr
        );
    }
    let total_sockets = sockets.len();
    let min_kcp_len = crate::kcp_stream::KcpStream::min_packet_len();

    let mut join_set = JoinSet::new();
    for (idx, socket) in sockets.into_iter().enumerate() {
        let initial_delay =
            SYMMETRIC_HOST_BATCH_INTERVAL * (idx / SYMMETRIC_HOST_BATCH_SIZE) as u32;
        join_set.spawn(async move {
            if !initial_delay.is_zero() {
                tokio::time::sleep(initial_delay).await;
            }
            let tid = crate::common::next_punch_tid();
            let probe = crate::common::make_punch_probe(tid);
            let _ = socket.send(&probe).await;

            let mut retry_interval = Duration::from_millis(220);
            const MAX_RETRY_INTERVAL: Duration = Duration::from_millis(320);
            let mut next_probe = TokioInstant::now() + retry_interval;
            let mut buf = [0u8; 1500];
            let mut recv_errors = 0u32;
            let mut consecutive_resets = 0u32;

            loop {
                tokio::select! {
                    _ = sleep_until(next_probe) => {
                        let _ = socket.send(&probe).await;
                        retry_interval = std::cmp::min(retry_interval.mul_f64(1.4), MAX_RETRY_INTERVAL);
                        next_probe = TokioInstant::now() + retry_interval;
                    }
                    res = socket.recv(&mut buf) => {
                        match res {
                            Ok(n) => {
                                consecutive_resets = 0;
                                let pkt = &buf[..n];
                                if crate::common::parse_punch_ack(pkt) == Some(tid) {
                                    return (socket, None);
                                }
                                if crate::common::parse_punch_probe(pkt).is_some() {
                                    let _ = socket.send(&probe).await;
                                    next_probe = TokioInstant::now() + Duration::from_millis(40);
                                    continue;
                                }
                                if crate::common::parse_punch_ack(pkt).is_none() && n >= min_kcp_len {
                                    return (socket, Some(bytes::BytesMut::from(pkt)));
                                }
                            }
                            Err(e) => {
                                handle_symmetric_recv_error(
                                    &e,
                                    &mut recv_errors,
                                    &mut consecutive_resets,
                                    "Symmetric-host UDP punch recv error",
                                )
                                .await;
                            }
                        }
                    }
                }
            }
        });
    }

    let deadline = start + Duration::from_millis(timeout_ms);
    let mut winner = None;
    loop {
        let remaining = deadline.saturating_duration_since(TokioInstant::now());
        if remaining.is_zero() {
            break;
        }
        match tokio::time::timeout(remaining, join_set.join_next()).await {
            Ok(Some(Ok(res))) => {
                winner = Some(res);
                break;
            }
            Ok(Some(Err(_))) => {
                if join_set.is_empty() {
                    break;
                }
            }
            Ok(None) | Err(_) => break,
        }
    }
    join_set.abort_all();
    while join_set.join_next().await.is_some() {}
    drop(probe_guard);

    let Some((winner, init_packet)) = winner else {
        bail!(
            "Symmetric-host UDP punch timed out after {:?} ({} sockets, peer {})",
            start.elapsed(),
            total_sockets,
            peer_addr
        );
    };

    log::info!(
        "Symmetric-host UDP punch succeeded in {:?} using {} sockets (peer {})",
        start.elapsed(),
        total_sockets,
        peer_addr
    );
    hbb_common::udp::expand_direct_udp_socket_buffers(&winner);
    crate::kcp_stream::KcpStream::accept(
        winner,
        Duration::from_millis(CONNECT_TIMEOUT as _),
        init_packet,
    )
    .await
    .map_err(|err| {
        log::debug!("Failed to accept symmetric-host KCP stream: {}", err);
        anyhow::anyhow!(err)
    })
}

async fn udp_nat_listen_symmetric(
    socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    _peer_addr_v4: SocketAddr,
    server: ServerPtr,
    meta: ConnectionMeta,
    slot: PunchSlot,
) -> ResultType<()> {
    let tm = Instant::now();
    let socket_cloned = socket.clone();
    let seed = crate::common::next_punch_tid();
    let probe_ports = generate_symmetric_probe_ports(
        peer_addr.port(),
        SYMMETRIC_RANDOM_PROBE_COUNT,
        seed,
    );
    let func = async {
        let (real_src, init_packet) = punch_udp_listen_symmetric(
            socket.clone(),
            peer_addr,
            probe_ports,
            SYMMETRIC_LISTEN_TIMEOUT,
        )
        .await?;
        let stream = crate::kcp_stream::KcpStream::accept(
            socket,
            Duration::from_millis(CONNECT_TIMEOUT as _),
            init_packet,
        )
        .await?;
        drop(slot);
        crate::server::create_tcp_connection(server, stream.1, real_src, true, meta).await?;
        Ok(())
    };
    func.await.map_err(|e: anyhow::Error| {
        anyhow::anyhow!(
            "Stop symmetric UDP listening on {:?} for remote {peer_addr} with KCP, {:?} elapsed: {e}",
            socket_cloned.local_addr(),
            tm.elapsed()
        )
    })?;
    Ok(())
}

/// Where the repeats start, and the factor they slow by. The controller's SYN arrives once, at an
/// instant we are never told, inside a window we are not told either: `Client::connect` sizes its
/// dial only after our PunchHoleSent, from its own rendezvous time and the direct failures it has
/// recorded for us - `CONNECT_TIMEOUT` between two known-asymmetric NATs that never failed, as
/// little as a second once one has. So the repeats cover our own ceiling instead, `CONNECT_TIMEOUT`,
/// which is as long as the accept below has always been willing to take a connection, and back
/// off across it: dense at the start, where every window begins and the short ones end, sparse
/// afterwards, which is `punch_udp`'s shape for the same reason.
const PUNCH_INTERVAL: f32 = 0.15;
const PUNCH_BACKOFF: f32 = 1.5;
const PUNCH_MAX_INTERVAL: f32 = 2.0;
/// How long a punch in flight may run past the deadline, and the only timer it runs on. A punch
/// is cancel-safe while it is still in SYN_SENT and not once the controller's SYN has crossed it:
/// the socket is then half way through a handshake, and dropping it there cuts the connection the
/// controller is opening - which its `connect` has already returned, so that attempt fails
/// outright rather than falling back to relay. A timer cannot tell the two states apart, so no
/// punch is cut on a schedule of its own, and none needs to be. A gateway that answers with RST
/// fails the connect at once, and the loop punches again. One that drops the SYN in silence
/// leaves the socket in SYN_SENT, where it holds the mapping open and the kernel re-sends the
/// SYN, and any SYN of the controller's that arrives crosses it - a second punch has nothing to
/// add. That leaves the deadline, and this much past it lets a crossing begun just before it
/// complete; Windows gives a SYN up at about 21s anyway.
const PUNCH_GRACE: u64 = 3000;

/// The punch above leaves before hbbs has told the controller where to dial, so it is never in
/// flight at the same time as the controller's SYN: it opens our NAT, meets nothing, and a gateway
/// that answers it with RST takes the mapping down with it - leaving the listener below waiting on
/// a hole that no longer exists. Punching again across the window in which the controller dials
/// rebuilds it, and once the controller sits in SYN_SENT one of those punches meets its SYN and
/// completes as a simultaneous open: a second way in, which a single punch never had.
///
/// `slot` is this punch's place among `TCP_PUNCHES`, given back the moment a connection is in
/// hand and before the session runs on it: from there the connection layer's own limits apply.
async fn punch_tcp_until_connected(
    server: ServerPtr,
    peer_addr: SocketAddr,
    local_addr: SocketAddr,
    meta: ConnectionMeta,
    slot: PunchSlot,
) {
    use hbb_common::tcp::new_listener;
    // Shadows the module's `std::time::Instant`: the deadline is held against tokio's sleeps and
    // timeouts, so it runs on their clock.
    use hbb_common::tokio::time::Instant;

    // Not fatal on its own - the punch below can still meet the controller's SYN without it, and
    // that half is the one a listener the OS refused to bind could not have covered anyway.
    let listener = match new_listener(local_addr, true).await {
        Ok(listener) => {
            log::info!("Server listening on: {local_addr}");
            Some(listener)
        }
        Err(err) => {
            log::warn!("Failed to listen on {local_addr} after punching: {err}");
            None
        }
    };
    // Bounds both halves: the punch keeps the mapping open only while the accept is still
    // willing to take a connection through it.
    let until = Instant::now() + Duration::from_millis(CONNECT_TIMEOUT);
    let punch = punch_until(until, peer_addr, |ms| {
        socket_client::connect_tcp_local(peer_addr, Some(local_addr), ms)
    });
    let Some(listener) = listener else {
        if let Some(stream) = punch.await {
            drop(slot);
            serve_punched(server, stream, peer_addr, meta).await;
        }
        return;
    };
    // Accepting in a loop, not once: a transient `accept` error must not spend the whole window
    // the controller still has to arrive in.
    let accept = async {
        loop {
            let left = until.saturating_duration_since(Instant::now()).as_millis() as u64;
            if left == 0 {
                break;
            }
            match hbb_common::timeout(left, listener.accept()).await {
                // Not filtered by address, as `accept_connection` never did: hbbs saw the
                // controller through one mapping and a NAT that pools its external addresses may
                // dial us from another, and what keeps `meta`'s control permissions from a second
                // peer is the handshake, plus that exactly one connection is ever served.
                Ok(Ok(accepted)) => return Some(accepted),
                Ok(Err(err)) => {
                    log::warn!("Failed to accept from {peer_addr}: {err}");
                    // One that persists - EMFILE, say - would otherwise spin here for the window.
                    sleep(1.).await;
                }
                Err(_) => break,
            }
        }
        log::info!("Nothing connected to the hole punched to {peer_addr}");
        None
    };
    // Only the accept races the punch. Racing `accept_connection` instead would race the whole
    // session it goes on to run, so a punch landing mid-session would tear that session down.
    //
    // Whichever arrives first is the one connection this request produces. Serving the loser too
    // would give a second peer the control permissions hbbs granted for this one controller, and
    // no test on the connection itself can tell the two apart before `create_tcp_connection` has
    // spoken to it - so the invariant is kept here, by there being no second serve.
    let punched = select! {
        // Both ready at once is two connections, not one seen twice - a crossing carries the
        // punch's four-tuple, which the listener never matches - and the punch is the one kept:
        // it is known to have met something at the address hbbs gave, where the accept takes
        // any address, and dropping it would reset the connection the controller is opening.
        biased;
        Some(stream) = punch => stream,
        Some((stream, addr)) = accept => {
            drop(slot);
            return accept_punched_connection(server, stream, addr, meta).await;
        }
        else => return,
    };
    drop(slot);
    serve_punched(server, punched, peer_addr, meta).await;
}

/// The repeats of `punch_tcp_until_connected`, over any punch rather than `connect_tcp_local`
/// alone.
async fn punch_until<T, F, Fut>(
    until: tokio::time::Instant,
    peer_addr: SocketAddr,
    mut punch: F,
) -> Option<T>
where
    F: FnMut(u64) -> Fut,
    Fut: std::future::Future<Output = ResultType<T>>,
{
    use hbb_common::tokio::time::Instant;

    let mut interval = PUNCH_INTERVAL;
    let mut round = 0;
    loop {
        // The deadline decides whether another punch starts, never how long one already in
        // flight may take: that one runs to PUNCH_GRACE past it.
        let left = until.saturating_duration_since(Instant::now());
        if left.is_zero() {
            log::debug!("None of {round} punches to {peer_addr} was met");
            return None;
        }
        // Cut at the deadline rather than slept out past it, so the window ends on a punch and
        // not on a gap of up to PUNCH_MAX_INTERVAL: the controller's window opened after ours,
        // on the PunchHoleSent hbbs relayed, so one as long as ours is still open through our tail.
        tokio::time::sleep(Duration::from_secs_f32(interval).min(left)).await;
        interval = (interval * PUNCH_BACKOFF).min(PUNCH_MAX_INTERVAL);
        let ms = until.saturating_duration_since(Instant::now()).as_millis() as u64 + PUNCH_GRACE;
        match punch(ms).await {
            // The controller's SYN crossed this punch, so the stream is the connection it
            // dialed, not a spare one: dropping it would reset that connection.
            Ok(stream) => return Some(stream),
            // Not logged one by one, but the count says which gateway it was: RST fails a
            // punch at once and fits a dozen into the window, a silent drop holds the one
            // punch for the whole of it. `connect_tcp_local` keeps no errno anyway.
            Err(_) => round += 1,
        }
    }
}

async fn serve_punched(
    server: ServerPtr,
    stream: Stream,
    peer_addr: SocketAddr,
    meta: ConnectionMeta,
) {
    log::info!("Punched tcp hole to {peer_addr}, connected on the punch itself");
    if let Err(err) =
        crate::server::create_tcp_connection(server, stream, peer_addr, true, meta).await
    {
        log::warn!("Failed to serve the connection punched to {peer_addr}: {err}");
    }
}

/// The accept half of `accept_connection`, kept here because only the accept may race the punch.
async fn accept_punched_connection(
    server: ServerPtr,
    stream: tokio::net::TcpStream,
    addr: SocketAddr,
    meta: ConnectionMeta,
) {
    use crate::server::create_tcp_connection;

    stream.set_nodelay(true).ok();
    match stream.local_addr() {
        Ok(stream_addr) => {
            let stream = Stream::from(stream, stream_addr);
            if let Err(err) = create_tcp_connection(server, stream, addr, true, meta).await {
                log::warn!("Failed to serve the connection from {addr}: {err}");
            }
        }
        Err(err) => log::warn!("Failed to read the address accepted from {addr}: {err}"),
    }
}

// When config is not yet synced from root, register_pk may have already been sent with a new generated pk.
// After config sync completes, the pk may change. This struct detects pk changes and triggers
// a re-registration by setting key_confirmed to false.
// NOTE:
// This only corrects PK registration for the current ID. If root uses a non-default mac-generated ID,
// this does not resolve the multi-ID issue by itself.
pub struct CheckIfResendPk {
    pk: Option<Vec<u8>>,
}
impl CheckIfResendPk {
    pub fn new() -> Self {
        Self {
            pk: Config::get_cached_pk(),
        }
    }
}
impl Drop for CheckIfResendPk {
    fn drop(&mut self) {
        if SENT_REGISTER_PK.load(Ordering::SeqCst) && Config::get_cached_pk() != self.pk {
            Config::set_key_confirmed(false);
            log::info!("Set key_confirmed to false due to pk changed, will resend register_pk");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{
        anyhow, connection_meta, mpsc, tokio, wait_for_retry, AnswererSlot, Arc, AtomicUsize,
        Duration, IceRoute, Instant, IntoTargetAddr, IpAddr, NatType, Ordering, PunchHoleSent,
        RendezvousMediator, RendezvousMessage, SocketAddr, TestNatResponse, CONNECT_TIMEOUT,
        MANUAL_RESTARTED, MANUAL_RESTART_NOTIFY, MAX_WEBRTC_ANSWERERS, SHOULD_EXIT, TCP_PUNCHES,
        UDP_PUNCHES,
    };
    use hbb_common::{bytes, protobuf::Message as _};

    #[tokio::test]
    async fn manual_restart_interrupts_retry_wait() {
        const WAKE_TIMEOUT: Duration = Duration::from_secs(1);
        let waiting = wait_for_retry(
            (CONNECT_TIMEOUT / 1000) as _,
            MANUAL_RESTART_NOTIFY.notified(),
        );
        tokio::pin!(waiting);
        assert!(hbb_common::futures::poll!(waiting.as_mut()).is_pending());

        RendezvousMediator::restart();
        let result = tokio::time::timeout(WAKE_TIMEOUT, waiting).await;
        MANUAL_RESTARTED.store(false, Ordering::SeqCst);
        SHOULD_EXIT.store(false, Ordering::SeqCst);
        assert!(
            result.is_ok(),
            "restart must interrupt the pending retry delay"
        );
    }

    // The places are the bound and they come back on drop: a punch past the limit is declined
    // while the ones in flight are left alone, and the next one in is admitted only once a
    // place has actually been given back.
    #[test]
    fn test_punch_slots_cap_and_release() {
        for pool in [&UDP_PUNCHES, &TCP_PUNCHES] {
            let held: Vec<_> = (0..pool.max)
                .map(|_| pool.take().expect("a place up to the limit"))
                .collect();
            assert!(pool.take().is_none(), "the limit is the limit");
            drop(held);
            assert!(pool.take().is_some(), "a place comes back on drop");
        }
    }

    // Declined is the listen, never the reply: with no place the PunchHoleSent still goes out,
    // carrying the answer and the v6 address the controller's other transports run on, and the
    // call returns at once - a listen would have waited for the peer's probe and failed without.
    #[tokio::test]
    async fn a_declined_udp_punch_still_replies() {
        let hbbs = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let host = hbbs.local_addr().unwrap();
        let mediator = RendezvousMediator {
            addr: host.into_target_addr().unwrap(),
            host: host.to_string(),
            host_prefix: String::new(),
            keep_alive: 0,
        };
        let msg_punch = PunchHoleSent {
            webrtc_sdp_answer: "answer".to_owned(),
            socket_addr_v6: bytes::Bytes::from_static(b"v6"),
            ..Default::default()
        };
        mediator
            .punch_udp_hole(
                host,
                crate::server::new_for_test(),
                msg_punch,
                connection_meta(None, None),
                None,
            )
            .await
            .expect("declined is not an error, and not a listen");
        let mut buf = [0u8; 4096];
        let (n, _) = hbb_common::timeout(3000, hbbs.recv_from(&mut buf))
            .await
            .expect("the reply must reach hbbs")
            .unwrap();
        let sent = RendezvousMessage::parse_from_bytes(&buf[..n]).unwrap();
        let sent = sent.punch_hole_sent();
        assert_eq!(sent.webrtc_sdp_answer, "answer");
        assert_eq!(&sent.socket_addr_v6[..], b"v6");
    }

    fn queue(route: &mut IceRoute, candidate: &str) -> bool {
        route.queue(candidate.to_owned())
    }

    #[test]
    fn the_re_sent_copy_does_not_spend_a_queue_slot() {
        // Two slots, three sends: without the dedup the re-send takes the second and "relay",
        // the one that traverses NAT, is the one refused.
        let (tx, mut rx) = mpsc::channel::<String>(2);
        let mut route = IceRoute::new(tx);
        for _ in 0..2 {
            assert!(queue(&mut route, "host"));
        }
        assert!(queue(&mut route, "relay"));
        let mut queued = Vec::new();
        while let Ok(candidate) = rx.try_recv() {
            queued.push(candidate);
        }
        assert_eq!(queued, vec!["host".to_owned(), "relay".to_owned()]);
    }

    #[test]
    fn test_answerer_slots_cap_and_release() {
        let held: Vec<_> = (0..MAX_WEBRTC_ANSWERERS)
            .map(|_| AnswererSlot::take().unwrap())
            .collect();
        assert!(AnswererSlot::take().is_none());
        drop(held);
        assert!(AnswererSlot::take().is_some());
    }

    #[test]
    fn relay_request_must_name_a_relay_this_peer_offered() {
        let host: std::net::SocketAddr = "127.0.0.1:21116".parse().unwrap();
        let mediator = RendezvousMediator {
            addr: host.into_target_addr().unwrap(),
            host: host.to_string(),
            host_prefix: String::new(),
            keep_alive: 0,
        };
        let now = Instant::now();
        super::remember_reported_relay("reported-relay.example", now);
        let request = |relay_server: &str, uuid: &str| super::RequestRelay {
            relay_server: relay_server.to_owned(),
            uuid: uuid.to_owned(),
            ..Default::default()
        };
        let uuid = "e4c181d0-41c7-4ae6-8ef0-36581b6b2b12";
        let reported = request("reported-relay.example:21117", uuid);
        assert!(mediator.check_relay_request(&reported, now).is_ok());
        let unknown = request("other-host.example:21117", uuid);
        assert!(mediator.check_relay_request(&unknown, now).is_err());
        let bad_uuid = request("reported-relay.example", "a\r\nb");
        assert!(mediator.check_relay_request(&bad_uuid, now).is_err());
        let fallback = request(&mediator.get_relay_server(String::new()), uuid);
        assert!(mediator.check_relay_request(&fallback, now).is_ok());
        let expired = now + super::REPORTED_RELAY_TTL;
        assert!(mediator.check_relay_request(&reported, expired).is_err());
        // Not at `expired`: an insert that late would purge what parallel tests just reported.
        super::remember_reported_relay(
            "reported-relay.example",
            now + super::REPORTED_RELAY_TTL / 2,
        );
        assert!(mediator.check_relay_request(&reported, expired).is_ok());
    }

    #[test]
    fn reported_relay_is_refused_once_it_expires() {
        let reported_at = Instant::now();
        super::remember_reported_relay("expiring-relay.example", reported_at);
        let just_before = reported_at + super::REPORTED_RELAY_TTL - Duration::from_secs(1);
        assert!(super::is_reported_relay(
            "expiring-relay.example:21117",
            just_before
        ));
        let expired = reported_at + super::REPORTED_RELAY_TTL;
        assert!(!super::is_reported_relay(
            "expiring-relay.example:21117",
            expired
        ));
    }

    #[test]
    fn reporting_a_relay_again_restarts_its_expiry() {
        let first = Instant::now();
        let again = first + super::REPORTED_RELAY_TTL / 2;
        super::remember_reported_relay("refreshed-relay.example", first);
        super::remember_reported_relay("refreshed-relay.example", again);
        let past_first = first + super::REPORTED_RELAY_TTL;
        assert!(super::is_reported_relay(
            "refreshed-relay.example",
            past_first
        ));
        let past_again = again + super::REPORTED_RELAY_TTL;
        assert!(!super::is_reported_relay(
            "refreshed-relay.example",
            past_again
        ));
    }

    #[test]
    fn tailscale_direct_addr_only_binds_when_direct_server_disabled() {
        use std::net::{IpAddr, Ipv4Addr, SocketAddr};

        let ts_ip = Ipv4Addr::new(100, 64, 12, 34);
        assert_eq!(
            super::desired_tailscale_direct_addr(false, false, Some(ts_ip), 21218),
            Some(SocketAddr::new(IpAddr::V4(ts_ip), 21218))
        );
        assert_eq!(
            super::desired_tailscale_direct_addr(true, false, Some(ts_ip), 21218),
            None
        );
        assert_eq!(
            super::desired_tailscale_direct_addr(false, true, Some(ts_ip), 21218),
            None
        );
        assert_eq!(
            super::desired_tailscale_direct_addr(false, false, None, 21218),
            None
        );
    }

    #[test]
    fn decide_v4_punch_mode_routes_one_sided_symmetric_to_udp_and_dual_or_forced_to_relay() {
        let asym = NatType::ASYMMETRIC as i32;
        let sym = NatType::SYMMETRIC as i32;
        let unk = NatType::UNKNOWN_NAT as i32;

        // One-sided symmetric (symmetric peer -> asymmetric host) with valid udp_port -> UdpSymmetric.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), asym, false, 41234, false, false),
            super::V4PunchMode::UdpSymmetric
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), asym, false, 41234, true, true),
            super::V4PunchMode::UdpSymmetric
        );
        // Dual symmetric -> Relay.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), sym, false, 41234, false, false),
            super::V4PunchMode::Relay
        );
        // Reverse one-sided symmetric (asymmetric peer -> symmetric host) with valid udp_port -> UdpSymmetricHost.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), sym, false, 41234, false, false),
            super::V4PunchMode::UdpSymmetricHost
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), sym, false, 41234, true, true),
            super::V4PunchMode::UdpSymmetricHost
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), sym, false, 0, false, false),
            super::V4PunchMode::Relay
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), sym, true, 41234, false, false),
            super::V4PunchMode::Relay
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::UNKNOWN_NAT), sym, false, 41234, false, false),
            super::V4PunchMode::Relay
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), unk, false, 41234, false, false),
            super::V4PunchMode::Relay
        );
        // Force relay -> Relay even for one-sided symmetric.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), asym, true, 41234, false, false),
            super::V4PunchMode::Relay
        );
        // udp_port == 0 -> Relay when peer is symmetric.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::SYMMETRIC), asym, false, 0, false, false),
            super::V4PunchMode::Relay
        );
        // Asymmetric <-> Asymmetric -> UdpNormal / WebRtcOnly / Tcp.
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), asym, false, 41234, false, false),
            super::V4PunchMode::UdpNormal
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), asym, false, 0, false, true),
            super::V4PunchMode::WebRtcOnly
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), asym, false, 0, false, false),
            super::V4PunchMode::Tcp
        );
        assert_eq!(
            super::decide_v4_punch_mode(Ok(NatType::ASYMMETRIC), asym, false, 0, true, true),
            super::V4PunchMode::Relay
        );
    }

    #[test]
    fn symmetric_probe_ports_include_sequential_window_and_unique_valid_random_ports() {
        let ports = super::generate_symmetric_probe_ports(30_000, 512, 0x1234_5678_9ABC_DEF0);
        assert_eq!(ports[0], 30_000);
        for d in 1..=8u16 {
            assert!(ports.contains(&(30_000 - d)), "missing -{d}");
        }
        for d in 1..=128u16 {
            assert!(ports.contains(&(30_000 + d)), "missing +{d}");
        }
        assert_eq!(ports.len(), 1 + 8 + 128 + 512);
        let unique: std::collections::HashSet<u16> = ports.iter().copied().collect();
        assert_eq!(unique.len(), ports.len());
        assert!(ports.iter().all(|&p| p >= 1));

        let is_seq = |p: u16| (29_992..=30_128).contains(&p);
        assert!(ports.iter().copied().filter(|&p| !is_seq(p)).all(|p| p >= 1024));
        // First batch (ports[1..25]) holds the tight +1..+16 forward burst alongside random ports.
        for d in 1..=16u16 {
            assert!(
                ports[1..25].contains(&(30_000 + d)),
                "missing tight forward +{d} in first batch"
            );
        }
        let early_random = ports[1..25].iter().copied().filter(|&p| !is_seq(p)).count();
        assert_eq!(early_random, 8);

        // Lower boundary port = 1.
        let low = super::generate_symmetric_probe_ports(1, 32, 7);
        assert_eq!(low[0], 1);
        assert!(low.iter().all(|&p| p >= 1));
        assert!(!low.contains(&0));
        assert_eq!(
            low.iter().copied().collect::<std::collections::HashSet<u16>>().len(),
            low.len()
        );
        assert_eq!(low.len(), 1 + 128 + 32);

        // Upper boundary port = 65535.
        let high = super::generate_symmetric_probe_ports(65_535, 32, 9);
        assert_eq!(high[0], 65_535);
        for d in 1..=8u16 {
            assert!(high.contains(&(65_535 - d)));
        }
        assert_eq!(
            high.iter().copied().collect::<std::collections::HashSet<u16>>().len(),
            high.len()
        );
        assert_eq!(high.len(), 1 + 8 + 32);
    }

    #[test]
    fn classify_symmetric_inbound_rejects_wrong_ip_junk_and_stale_packets() {
        let expected_ip: IpAddr = "203.0.113.10".parse().unwrap();
        let expected_src = SocketAddr::new(expected_ip, 45001);
        let wrong_ip_src = SocketAddr::new("203.0.113.99".parse().unwrap(), 45001);
        let zero_port_src = SocketAddr::new(expected_ip, 0);
        let host_tid = 0x1122_3344_5566_7788u64;
        let peer_tid = 0x8877_6655_4433_2211u64;

        let peer_probe = crate::common::make_punch_probe(peer_tid);
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &peer_probe),
            super::SymmetricInbound::PeerProbe(peer_tid)
        );
        assert_eq!(
            super::classify_symmetric_inbound(wrong_ip_src, expected_ip, host_tid, &peer_probe),
            super::SymmetricInbound::Ignore
        );
        assert_eq!(
            super::classify_symmetric_inbound(zero_port_src, expected_ip, host_tid, &peer_probe),
            super::SymmetricInbound::Ignore
        );

        let zero_tid_probe = crate::common::make_punch_probe(0);
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &zero_tid_probe),
            super::SymmetricInbound::Ignore
        );
        let self_tid_probe = crate::common::make_punch_probe(host_tid);
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &self_tid_probe),
            super::SymmetricInbound::Ignore
        );

        let host_ack = crate::common::make_punch_ack(host_tid);
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &host_ack),
            super::SymmetricInbound::HostAck
        );
        let wrong_ack = crate::common::make_punch_ack(host_tid ^ 1);
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &wrong_ack),
            super::SymmetricInbound::Ignore
        );

        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &[]),
            super::SymmetricInbound::Ignore
        );
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, b"junk-pkt"),
            super::SymmetricInbound::Ignore
        );

        let mut nat_resp = RendezvousMessage::new();
        nat_resp.set_test_nat_response(TestNatResponse {
            port: 12345,
            ..Default::default()
        });
        let nat_bytes = nat_resp.write_to_bytes().unwrap();
        assert_eq!(
            super::classify_symmetric_inbound(expected_src, expected_ip, host_tid, &nat_bytes),
            super::SymmetricInbound::Ignore
        );
    }

    #[tokio::test]
    async fn symmetric_udp_loopback_learns_new_port_ignores_junk_and_transfers_kcp() {
        let host_sock = Arc::new(tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let host_addr = host_sock.local_addr().unwrap();

        // Keep an unused socket bound so its stale port A is never picked by client sockets.
        let stale_unused_sock = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let stale_addr = stale_unused_sock.local_addr().unwrap();

        let junk_sock = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let junk_addr = junk_sock.local_addr().unwrap();
        let mut nat_resp = RendezvousMessage::new();
        nat_resp.set_test_nat_response(TestNatResponse {
            port: stale_addr.port() as i32,
            ..Default::default()
        });
        let stale_nat_bytes = nat_resp.write_to_bytes().unwrap();

        // Pre-seed stale/junk datagrams before punch starts and keep sending during Phase 1/2.
        let _ = junk_sock.send_to(&[], host_addr).await;
        let _ = junk_sock.send_to(&stale_nat_bytes, host_addr).await;
        let junk_task = tokio::spawn(async move {
            for _ in 0..8 {
                let _ = junk_sock.send_to(b"random-junk-payload", host_addr).await;
                let _ = junk_sock.send_to(&stale_nat_bytes, host_addr).await;
                tokio::time::sleep(Duration::from_millis(15)).await;
            }
        });

        let client_primary = Arc::new(tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let probe_ports = super::generate_symmetric_probe_ports(stale_addr.port(), 64, 42);

        let host_fut = async {
            let (real_src, init_packet) = super::punch_udp_listen_symmetric(
                host_sock.clone(),
                stale_addr,
                probe_ports,
                Duration::from_millis(2500),
            )
            .await?;
            assert_ne!(real_src, stale_addr);
            assert_ne!(real_src, junk_addr);
            assert_ne!(real_src, host_addr);
            let kcp = crate::kcp_stream::KcpStream::accept(
                host_sock,
                Duration::from_secs(5),
                init_packet,
            )
            .await?;
            Ok::<_, anyhow::Error>((real_src, kcp))
        };
        let client_fut = crate::client::udp_nat_connect_symmetric(client_primary, host_addr, 2500);

        let (host_res, client_res) = tokio::join!(host_fut, client_fut);
        junk_task.abort();
        drop(stale_unused_sock);

        let (_real_src, (_host_kcp, mut host_stream)) = host_res.expect("host symmetric accept");
        let (mut client_stream, _client_kcp, typ) = client_res.expect("client symmetric connect");
        assert_eq!(typ, "UDP");

        client_stream
            .send_bytes(bytes::Bytes::from_static(b"sym-ping"))
            .await
            .unwrap();
        let got_ping = host_stream.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got_ping[..], b"sym-ping");

        host_stream
            .send_bytes(bytes::Bytes::from_static(b"sym-pong"))
            .await
            .unwrap();
        let got_pong = client_stream.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got_pong[..], b"sym-pong");
    }

    #[tokio::test]
    async fn symmetric_host_udp_loopback_learns_new_port_ignores_foreign_ip_and_transfers_kcp() {
        // Keep an unused socket bound so its stale port A is never picked by host sockets.
        let stale_unused_sock = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let stale_addr = stale_unused_sock.local_addr().unwrap();

        let client_sock = Arc::new(tokio::net::UdpSocket::bind("0.0.0.0:0").await.unwrap());
        let client_port = client_sock.local_addr().unwrap().port();
        let client_addr = SocketAddr::new(IpAddr::V4(std::net::Ipv4Addr::LOCALHOST), client_port);

        let host_primary = Arc::new(tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap());
        assert_ne!(host_primary.local_addr().unwrap(), stale_addr);

        let junk_sock = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let foreign_sock = tokio::net::UdpSocket::bind("127.0.0.2:0").await.ok();
        let foreign_probe = crate::common::make_punch_probe(0xCAFE_BABE_1234_5678);
        if let Some(ref fs) = foreign_sock {
            let _ = fs.send_to(&foreign_probe, client_addr).await;
        }
        let _ = junk_sock.send_to(b"junk-before-punch", client_addr).await;
        let junk_task = tokio::spawn(async move {
            for _ in 0..8 {
                if let Some(ref fs) = foreign_sock {
                    let _ = fs.send_to(&foreign_probe, client_addr).await;
                }
                let _ = junk_sock.send_to(b"junk-during-punch", client_addr).await;
                tokio::time::sleep(Duration::from_millis(15)).await;
            }
        });

        let host_fut = super::udp_nat_accept_symmetric_host(host_primary, client_addr, 2600);
        let client_fut =
            crate::client::udp_nat_connect_symmetric_host(client_sock, stale_addr, 2600);

        let (host_res, client_res) = tokio::join!(host_fut, client_fut);
        junk_task.abort();
        drop(stale_unused_sock);

        let (_host_kcp, mut host_stream) = host_res.expect("host symmetric-host accept");
        let (mut client_stream, _client_kcp, typ) =
            client_res.expect("client symmetric-host connect");
        assert_eq!(typ, "UDP");

        client_stream
            .send_bytes(bytes::Bytes::from_static(b"sym-host-ping"))
            .await
            .unwrap();
        let got_ping = host_stream.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got_ping[..], b"sym-host-ping");

        host_stream
            .send_bytes(bytes::Bytes::from_static(b"sym-host-pong"))
            .await
            .unwrap();
        let got_pong = client_stream.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got_pong[..], b"sym-host-pong");
    }

    #[test]
    fn symmetric_probe_socket_guard_caps_shrinks_and_releases() {
        let counter = AtomicUsize::new(0);
        let mut g1 = super::SymmetricProbeSocketGuard::try_acquire_from(&counter, 256, 127).unwrap();
        assert_eq!(g1.count(), 127);
        assert_eq!(counter.load(Ordering::Acquire), 127);
        g1.shrink_to(100);
        assert_eq!(counter.load(Ordering::Acquire), 100);

        let g2 = super::SymmetricProbeSocketGuard::try_acquire_from(&counter, 256, 200).unwrap();
        assert_eq!(g2.count(), 156);
        assert_eq!(counter.load(Ordering::Acquire), 256);

        assert!(super::SymmetricProbeSocketGuard::try_acquire_from(&counter, 256, 1).is_none());
        drop(g1);
        assert_eq!(counter.load(Ordering::Acquire), 156);
        drop(g2);
        assert_eq!(counter.load(Ordering::Acquire), 0);
    }
}
