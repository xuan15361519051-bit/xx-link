use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex, RwLock,
};

use base::message_proto::{
    login_response, message, misc, video_frame, Hash, Message, PeerInfo, TestDelay,
};
use bytes::Bytes;
use hbb_common::{
    anyhow::anyhow,
    bail,
    config::CONNECT_TIMEOUT,
    log,
    protobuf::{Enum as _, Message as _},
    rendezvous_proto::{
        rendezvous_message, ConnType, NatType, PunchHoleRequest, RendezvousMessage,
    },
    timeout,
    tokio::{
        self,
        sync::{mpsc, oneshot},
        time::{Duration, Instant},
    },
    AddrMangle, ResultType, Stream,
};

use super::{
    test_udp_uat, udp_nat_connect, udp_nat_connect_symmetric_host,
    udp_nat_connect_symmetric_with_extra, Client, LoginConfigHandler,
    SYMMETRIC_UDP_PUNCH_EXTRA_SOCKETS, SYMMETRIC_UDP_PUNCH_TIMEOUT_MS,
};
use crate::{
    common::{connect_tcp_direct, new_direct_udp_for_unverified_direct},
    kcp_stream::KcpStream,
    secure_tcp,
};

// Space the later rounds across a temporary relay session, including network changes.
const UPGRADE_ROUND_DELAYS_DESKTOP_SECS: &[u64] = &[2, 5, 10, 20, 35, 50, 60, 60];
const UPGRADE_ROUND_DELAYS_MOBILE_SECS: &[u64] = &[3, 8, 22, 45, 60, 60, 45];
const MOBILE_DIRECT_UPGRADE_EXTRA_SOCKETS: usize = 31;
const UPGRADE_UDP_UAT_WAIT_MS: u64 = 400;
const UPGRADE_PUNCH_RESPONSE_TIMEOUT_MS: u64 = 3_000;
const UPGRADE_HASH_TIMEOUT_MS: u64 = 2_000;
const UPGRADE_LOGIN_RESPONSE_TIMEOUT_MS: u64 = 2_500;

fn direct_upgrade_round_delays(is_mobile: bool) -> &'static [u64] {
    if is_mobile {
        UPGRADE_ROUND_DELAYS_MOBILE_SECS
    } else {
        UPGRADE_ROUND_DELAYS_DESKTOP_SECS
    }
}

fn direct_upgrade_symmetric_extra_sockets(is_mobile: bool) -> usize {
    if is_mobile {
        MOBILE_DIRECT_UPGRADE_EXTRA_SOCKETS
    } else {
        SYMMETRIC_UDP_PUNCH_EXTRA_SOCKETS
    }
}

pub(crate) struct UpgradedDirectStream {
    #[cfg(target_os = "android")]
    pub(super) network: tokio::sync::watch::Receiver<()>,
    pub(crate) peer: Stream,
    pub(crate) kcp: Option<KcpStream>,
    pub(crate) stream_type: &'static str,
    pub(crate) new_hash: Hash,
    pub(crate) preview: DirectPreview,
    pub(crate) peer_info: PeerInfo,
    pub(crate) trust: crate::trusted_devices::client::Session,
    pub(crate) enable_trusted_devices: bool,
}

pub(crate) struct DirectUpgradeAbortGuard(Option<tokio::task::AbortHandle>);

impl DirectUpgradeAbortGuard {
    pub(crate) fn new(handle: tokio::task::AbortHandle) -> Self {
        Self(Some(handle))
    }

    pub(crate) fn disarm(&mut self) {
        self.0 = None;
    }
}

impl Drop for DirectUpgradeAbortGuard {
    fn drop(&mut self) {
        if let Some(handle) = self.0.take() {
            handle.abort();
        }
    }
}

pub(crate) fn should_attempt_background_direct_upgrade(
    direct: bool,
    is_default_conn: bool,
    is_force_relay: bool,
    is_proxy: bool,
    is_ws: bool,
    is_direct_ip_access: bool,
    rendezvous_server: &str,
    has_reusable_password: bool,
) -> bool {
    !direct
        && is_default_conn
        && !is_force_relay
        && !is_proxy
        && !is_ws
        && !is_direct_ip_access
        && !rendezvous_server.is_empty()
        && has_reusable_password
}

enum RoundAttempt {
    Upgraded(UpgradedDirectStream),
    RouteUnavailable(&'static str),
    StopAll(&'static str),
}

// A discarded candidate is a newer authenticated session. Closing it can
// lock the host even though the original relay is still in use.
pub(super) fn allows_candidate_login(lc: &LoginConfigHandler) -> bool {
    !lc.force_relay
        && !lc.get_toggle_option("lock-after-session-end")
        && !lc.get_toggle_option("privacy-mode")
        && lc.peer_info.as_ref().map_or(true, |pi| pi.displays.len() <= 1)
}

fn is_permanent_auth_error(err: &str) -> bool {
    err == super::LOGIN_MSG_PASSWORD_WRONG
        || err == super::LOGIN_MSG_PASSWORD_EMPTY
        || err == super::REQUIRE_2FA
        || err == super::LOGIN_MSG_2FA_WRONG
        || err == super::LOGIN_MSG_NO_PASSWORD_ACCESS
        || {
            let lower = err.to_ascii_lowercase();
            lower.contains("wrong password")
                || lower.contains("2fa")
                || lower.contains("no password access")
                || lower.contains("not allowed")
                || lower.contains("denied")
                || lower.contains("blocked")
                || lower.contains("too many wrong")
                || lower.contains("click")
        }
}

enum UpgradeLoginOutcome {
    PeerInfo(PeerInfo),
    StopAll(&'static str),
}

fn classify_upgrade_login_response(
    lr: base::message_proto::LoginResponse,
) -> ResultType<UpgradeLoginOutcome> {
    match lr.union {
        Some(login_response::Union::PeerInfo(pi)) => Ok(UpgradeLoginOutcome::PeerInfo(pi)),
        Some(login_response::Union::Error(err)) => {
            if is_permanent_auth_error(&err) {
                Ok(UpgradeLoginOutcome::StopAll("permanent auth failure"))
            } else {
                bail!("Direct upgrade login rejected: {}", err);
            }
        }
        _ => bail!("Direct upgrade login rejected"),
    }
}

async fn recv_upgrade_message(peer: &mut Stream, deadline: Instant) -> ResultType<Message> {
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero() {
        bail!("Direct upgrade message timed out");
    }
    let rem_ms = remaining.as_millis().clamp(1, u64::MAX as u128) as u64;
    match peer.next_timeout(rem_ms).await {
        Some(Ok(bytes)) => Ok(Message::parse_from_bytes(&bytes)?),
        Some(Err(e)) => Err(anyhow!(e)),
        None => bail!("Direct upgrade stream closed by peer"),
    }
}

fn decode_valid_ipv6_candidate(encoded: &[u8]) -> Option<std::net::SocketAddr> {
    if encoded.is_empty() {
        return None;
    }
    let addr = AddrMangle::decode(encoded);
    (addr.is_ipv6() && addr.port() > 0).then_some(addr)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum UpgradeIpv4PunchStrategy {
    Normal,
    SymmetricClient,
    SymmetricHost,
    DisabledByPeer,
    DualSymmetricStop,
    MissingEndpoint,
}

fn effective_upgrade_request_nat_type(my_nat_type: i32, escalate_to_symmetric: bool) -> NatType {
    if escalate_to_symmetric && my_nat_type == NatType::ASYMMETRIC as i32 {
        NatType::SYMMETRIC
    } else {
        NatType::from_i32(my_nat_type).unwrap_or(NatType::UNKNOWN_NAT)
    }
}

fn decide_upgrade_ipv4_strategy(
    resolved_udp_port: u16,
    has_v4_socket: bool,
    has_peer_addr: bool,
    ph_is_udp: bool,
    request_nat_type: NatType,
    peer_nat_type: NatType,
) -> UpgradeIpv4PunchStrategy {
    if !ph_is_udp {
        return UpgradeIpv4PunchStrategy::DisabledByPeer;
    }
    if peer_nat_type == NatType::SYMMETRIC {
        if request_nat_type == NatType::SYMMETRIC {
            return UpgradeIpv4PunchStrategy::DualSymmetricStop;
        }
        if resolved_udp_port > 0 && has_v4_socket && has_peer_addr {
            return UpgradeIpv4PunchStrategy::SymmetricHost;
        }
        return UpgradeIpv4PunchStrategy::MissingEndpoint;
    }
    if resolved_udp_port > 0 && has_v4_socket && has_peer_addr {
        if request_nat_type == NatType::SYMMETRIC {
            UpgradeIpv4PunchStrategy::SymmetricClient
        } else {
            UpgradeIpv4PunchStrategy::Normal
        }
    } else {
        UpgradeIpv4PunchStrategy::MissingEndpoint
    }
}

fn next_round_escalate_to_symmetric(
    already_escalated: bool,
    my_nat_type: i32,
    ipv4_strategy: Option<UpgradeIpv4PunchStrategy>,
    punch_connect_succeeded: bool,
) -> bool {
    already_escalated
        || (my_nat_type == NatType::ASYMMETRIC as i32
            && ipv4_strategy == Some(UpgradeIpv4PunchStrategy::Normal)
            && !punch_connect_succeeded)
}

async fn run_upgrade_round(
    probe: &tokio::sync::watch::Sender<&'static str>,
    lc: &Arc<RwLock<LoginConfigHandler>>,
    pure_peer_id: &str,
    rendezvous_server: &str,
    key: &str,
    token: &str,
    password_preset: &str,
    expected_secured: bool,
    expected_pk: Option<&[u8]>,
    my_nat_type: i32,
    escalate_to_symmetric: Arc<AtomicBool>,
) -> ResultType<RoundAttempt> {
    use hbb_common::futures::future::{select_ok, FutureExt};

    probe.send_replace("mapping");
    #[cfg(target_os = "android")]
    let network = {
        let network = crate::common::ANDROID_DEFAULT_NETWORK.subscribe();
        if !crate::get_udp_punch_enabled()
            || hbb_common::config::Config::is_proxy()
            || hbb_common::config::use_ws()
            || !allows_candidate_login(&lc.read().unwrap())
        {
            probe.send_replace("policy");
            return Ok(RoundAttempt::StopAll("session no longer allows direct probes"));
        }
        if crate::get_ipv6_punch_enabled() {
            crate::test_ipv6().await;
        }
        network
    };
    let uat_started = Instant::now();
    let udp_candidate = new_direct_udp_for_unverified_direct(rendezvous_server).await.ok();
    let udp_port = Arc::new(Mutex::new(0u16));
    let mut stop_udp_tx = None;
    let mut _uat_guard = None;
    let udp_socket = if let Some((udp_sock, server_addr)) = udp_candidate {
        let (tx, rx) = oneshot::channel::<()>();
        let uat_socket = udp_sock.clone();
        let uat_port = udp_port.clone();
        let uat_task = tokio::spawn(async move {
            let _ = test_udp_uat(uat_socket, server_addr, uat_port, rx).await;
        });
        stop_udp_tx = Some(tx);
        _uat_guard = Some(DirectUpgradeAbortGuard::new(uat_task.abort_handle()));
        Some(udp_sock)
    } else {
        None
    };

    let ipv6_candidate = if crate::get_ipv6_punch_enabled() {
        crate::get_ipv6_socket().await
    } else {
        None
    };

    let mut socket = connect_tcp_direct(rendezvous_server, CONNECT_TIMEOUT).await?;
    #[cfg(target_os = "android")]
    let my_nat_type = crate::common::refresh_nat_type_if_stale(
        rendezvous_server,
        socket.local_addr().ip(),
        my_nat_type,
    )
    .await;
    if !key.is_empty() && !token.is_empty() {
        secure_tcp(&mut socket, key)
            .await
            .map_err(|e| anyhow!("Direct upgrade failed to secure tcp: {e}"))?;
    }

    let resolved_udp_port = if udp_socket.is_some() {
        let uat_deadline = uat_started + Duration::from_millis(UPGRADE_UDP_UAT_WAIT_MS);
        loop {
            let port = *udp_port.lock().unwrap();
            if port > 0 {
                break port;
            }
            if Instant::now() >= uat_deadline {
                break 0;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    } else {
        0
    };
    if let Some(tx) = stop_udp_tx {
        let _ = tx.send(());
    }
    drop(_uat_guard);
    if resolved_udp_port == 0 && ipv6_candidate.is_none() {
        probe.send_replace("no_mapping");
        bail!("Direct upgrade has neither resolved UDP NAT port nor IPv6 candidate");
    }

    let (mut ipv6_socket, socket_addr_v6) = match ipv6_candidate {
        Some((sock, addr_bytes)) => (Some(sock), addr_bytes),
        None => (None, Bytes::new()),
    };

    let escalated_this_round = escalate_to_symmetric.load(Ordering::Acquire);
    let request_nat_type = effective_upgrade_request_nat_type(my_nat_type, escalated_this_round);
    let mut msg_out = RendezvousMessage::new();
    msg_out.set_punch_hole_request(PunchHoleRequest {
        id: pure_peer_id.to_owned(),
        token: token.to_owned(),
        nat_type: request_nat_type.into(),
        licence_key: key.to_owned(),
        conn_type: ConnType::DEFAULT_CONN.into(),
        version: crate::VERSION.to_owned(),
        udp_port: resolved_udp_port as _,
        force_relay: false,
        socket_addr_v6,
        webrtc_sdp_offer: String::new(),
        ..Default::default()
    });
    probe.send_replace("rendezvous");
    timeout(UPGRADE_PUNCH_RESPONSE_TIMEOUT_MS, socket.send(&msg_out)).await??;

    let punch_deadline = Instant::now() + Duration::from_millis(UPGRADE_PUNCH_RESPONSE_TIMEOUT_MS);
    let (mut new_peer, new_kcp, upgraded_stream_type, signed_id_pk) = loop {
        let remaining = punch_deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            bail!("Direct upgrade punch response timed out");
        }
        let rem_ms = remaining.as_millis().clamp(1, u64::MAX as u128) as u64;
        let Some(msg_in) = crate::get_next_nonkeyexchange_msg(&mut socket, Some(rem_ms)).await
        else {
            bail!("Direct upgrade punch socket closed or timed out");
        };
        match msg_in.union {
            Some(rendezvous_message::Union::RelayResponse(rr)) => {
                drop(socket);
                // Under double-Symmetric IPv4 CGNAT, hbbs replies with RelayResponse
                // carrying the peer's direct global IPv6 endpoint when both peers have IPv6.
                if let (Some(v6_sock), Some(peer_v6)) = (
                    ipv6_socket.take(),
                    decode_valid_ipv6_candidate(&rr.socket_addr_v6),
                ) {
                    if v6_sock.connect(peer_v6).await.is_ok() {
                        if let Ok((conn, kcp, _)) =
                            udp_nat_connect(v6_sock, "IPv6", SYMMETRIC_UDP_PUNCH_TIMEOUT_MS).await
                        {
                            let pk: Vec<u8> = rr.pk().into();
                            break (conn, kcp, "IPv6", pk);
                        }
                    }
                }
                probe.send_replace("relay_only");
                return Ok(RoundAttempt::RouteUnavailable("peer requested relay"));
            }
            Some(rendezvous_message::Union::PunchHoleResponse(ph)) => {
                drop(socket);
                let mut connect_futures = Vec::new();
                if let (Some(v6_sock), Some(peer_v6)) = (
                    ipv6_socket.take(),
                    decode_valid_ipv6_candidate(&ph.socket_addr_v6),
                ) {
                    if v6_sock.connect(peer_v6).await.is_ok() {
                        connect_futures.push(
                            async move {
                                let (conn, kcp, _) = udp_nat_connect(
                                    v6_sock,
                                    "IPv6",
                                    SYMMETRIC_UDP_PUNCH_TIMEOUT_MS,
                                )
                                .await?;
                                Ok::<_, hbb_common::anyhow::Error>((conn, kcp, "IPv6"))
                            }
                            .boxed(),
                        );
                    }
                }

                let peer_v4_addr = (!ph.socket_addr.is_empty())
                    .then(|| AddrMangle::decode(&ph.socket_addr))
                    .filter(|addr| addr.port() > 0);
                let ipv4_strategy = decide_upgrade_ipv4_strategy(
                    resolved_udp_port,
                    udp_socket.is_some(),
                    peer_v4_addr.is_some(),
                    ph.is_udp,
                    request_nat_type,
                    ph.nat_type(),
                );
                if let (Some(v4_sock), Some(peer_addr)) = (udp_socket, peer_v4_addr) {
                    match ipv4_strategy {
                        UpgradeIpv4PunchStrategy::Normal => {
                            connect_futures.push(
                                async move {
                                    v4_sock.connect(peer_addr).await?;
                                    let (conn, kcp, _) = udp_nat_connect(
                                        v4_sock,
                                        "UDP",
                                        SYMMETRIC_UDP_PUNCH_TIMEOUT_MS,
                                    )
                                    .await?;
                                    Ok::<_, hbb_common::anyhow::Error>((conn, kcp, "UDP"))
                                }
                                .boxed(),
                            );
                        }
                        UpgradeIpv4PunchStrategy::SymmetricClient => {
                            connect_futures.push(
                                async move {
                                    let extra_sockets =
                                        direct_upgrade_symmetric_extra_sockets(cfg!(any(
                                            target_os = "android",
                                            target_os = "ios"
                                        )));
                                    let (conn, kcp, _) = udp_nat_connect_symmetric_with_extra(
                                        v4_sock,
                                        peer_addr,
                                        SYMMETRIC_UDP_PUNCH_TIMEOUT_MS,
                                        extra_sockets,
                                    )
                                    .await?;
                                    Ok::<_, hbb_common::anyhow::Error>((conn, kcp, "UDP"))
                                }
                                .boxed(),
                            );
                        }
                        UpgradeIpv4PunchStrategy::SymmetricHost => {
                            connect_futures.push(
                                async move {
                                    let (conn, kcp, _) = udp_nat_connect_symmetric_host(
                                        v4_sock,
                                        peer_addr,
                                        SYMMETRIC_UDP_PUNCH_TIMEOUT_MS,
                                    )
                                    .await?;
                                    Ok::<_, hbb_common::anyhow::Error>((conn, kcp, "UDP"))
                                }
                                .boxed(),
                            );
                        }
                        UpgradeIpv4PunchStrategy::DisabledByPeer
                        | UpgradeIpv4PunchStrategy::DualSymmetricStop
                        | UpgradeIpv4PunchStrategy::MissingEndpoint => {}
                    }
                }

                if connect_futures.is_empty() {
                    match ipv4_strategy {
                        UpgradeIpv4PunchStrategy::DisabledByPeer => {
                            probe.send_replace("peer_disabled");
                            return Ok(RoundAttempt::StopAll("peer disabled UDP punch"));
                        }
                        UpgradeIpv4PunchStrategy::DualSymmetricStop => {
                            probe.send_replace("symmetric");
                            return Ok(RoundAttempt::RouteUnavailable("peer is symmetric NAT"));
                        }
                        _ => {
                            probe.send_replace("no_endpoint");
                            bail!("Direct upgrade punch hole returned no usable IPv4/IPv6 endpoint");
                        }
                    }
                }
                probe.send_replace("connect");
                let connect_res = select_ok(connect_futures).await;
                if !escalated_this_round
                    && next_round_escalate_to_symmetric(
                        escalated_this_round,
                        my_nat_type,
                        Some(ipv4_strategy),
                        connect_res.is_ok(),
                    )
                {
                    log::debug!(
                        "Direct upgrade escalating next round to symmetric UDP punch after normal UDP failure"
                    );
                    escalate_to_symmetric.store(true, Ordering::Release);
                }
                let ((conn, kcp, winner_type), _) = connect_res?;
                let pk: Vec<u8> = ph.pk.into();
                break (conn, kcp, winner_type, pk);
            }
            _ => {}
        }
    };
    probe.send_replace("auth");
    let new_pk = Client::secure_connection(pure_peer_id, signed_id_pk, key, &mut new_peer).await?;
    if new_peer.is_secured() != expected_secured {
        bail!(
            "Direct upgrade security state mismatch (expected={}, got={})",
            expected_secured,
            new_peer.is_secured()
        );
    }
    if let Some(expected_pk) = expected_pk {
        if new_pk.as_deref() != Some(expected_pk) {
            bail!("Direct upgrade peer public key mismatch");
        }
    }

    let hash_deadline = Instant::now() + Duration::from_millis(UPGRADE_HASH_TIMEOUT_MS);
    let new_hash = loop {
        let msg = recv_upgrade_message(&mut new_peer, hash_deadline).await?;
        match msg.union {
            Some(message::Union::Hash(h)) => break h,
            Some(message::Union::LoginResponse(lr)) => {
                bail!("Direct upgrade received unexpected LoginResponse before Hash: {:?}", lr.union);
            }
            _ => {}
        }
    };

    let (mut trust, login_msg) = {
        let lc_guard = lc.read().unwrap();
        if !allows_candidate_login(&lc_guard) {
            return Ok(RoundAttempt::StopAll("session no longer permits a parallel login"));
        }
        let trust = crate::trusted_devices::client::Session::new(
            &lc_guard,
            new_peer.is_secured(),
            new_pk.as_deref(),
        )?;
        let Some(password) = lc_guard.compute_silent_upgrade_password(password_preset, &new_hash)
        else {
            return Ok(RoundAttempt::StopAll(
                "no reusable password for silent direct upgrade",
            ));
        };
        let login_msg = lc_guard.create_login_msg_for_direct_upgrade(password);
        (trust, login_msg)
    };
    let login_msg = trust.login(login_msg).await?;
    timeout(UPGRADE_LOGIN_RESPONSE_TIMEOUT_MS, new_peer.send(&login_msg)).await??;

    let login_deadline = Instant::now() + Duration::from_millis(UPGRADE_LOGIN_RESPONSE_TIMEOUT_MS);
    let (peer_info, enable_trusted_devices) = loop {
        let msg = recv_upgrade_message(&mut new_peer, login_deadline).await?;
        if let Some(message::Union::LoginResponse(lr)) = msg.union {
            let enable_trusted_devices = trust.response(&lr).await?;
            match classify_upgrade_login_response(lr)? {
                UpgradeLoginOutcome::PeerInfo(pi) => break (pi, enable_trusted_devices),
                UpgradeLoginOutcome::StopAll(reason) => {
                    return Ok(RoundAttempt::StopAll(reason));
                }
            }
        }
    };

    probe.send_replace("preview");
    let preview = timeout(2500, preview_video(&mut new_peer, peer_info.current_display)).await??;
    Ok(RoundAttempt::Upgraded(UpgradedDirectStream {
        #[cfg(target_os = "android")]
        network,
        preview,
        peer: new_peer,
        kcp: new_kcp,
        stream_type: upgraded_stream_type,
        new_hash,
        peer_info,
        trust,
        enable_trusted_devices,
    }))
}

pub(crate) struct DirectPreview {
    pub(super) messages: Vec<Bytes>,
    pub(super) rtt: Duration,
}

impl DirectPreview {
    pub(super) fn acceptable(&self, relay: Option<Duration>) -> bool {
        // Allow some jitter on the first sample. The relay has a finite lifetime.
        relay.map_or(true, |r| self.rtt <= (r + Duration::from_millis(40)).max(r + r / 2))
    }
}

async fn preview_video(peer: &mut Stream, display: i32) -> ResultType<DirectPreview> {
    let mut probe = Message::new();
    probe.set_test_delay(TestDelay {
        time: -1,
        from_client: true,
        ..Default::default()
    });
    let start = Instant::now();
    peer.send(&probe).await?;
    let mut rtt = None;
    let mut key = false;
    let mut messages = Vec::new();
    let mut budget = 16 * 1024 * 1024usize;
    // Keep permission updates and every frame following the initial keyframe in order.
    loop {
        let bytes = peer.next().await.ok_or_else(|| anyhow!("Direct preview closed"))??;
        budget = budget.checked_sub(bytes.len()).ok_or_else(|| anyhow!("Direct preview too large"))?;
        let msg = Message::parse_from_bytes(&bytes)?;
        match &msg.union {
            Some(message::Union::TestDelay(t)) => {
                if !t.from_client {
                    peer.send(&msg).await?;
                } else if t.time == -1 {
                    rtt.get_or_insert_with(|| start.elapsed());
                }
            }
            Some(message::Union::VideoFrame(frame)) => {
                if frame.display != display {
                    bail!("Unexpected display during direct preview");
                }
                if !key {
                    use video_frame::Union::*;
                    key = match &frame.union {
                        Some(Vp8s(f) | Vp9s(f) | Av1s(f) | H264s(f) | H265s(f)) => {
                            f.frames.first().is_some_and(|f| f.key && !f.data.is_empty())
                        }
                        _ => false,
                    };
                    if !key {
                        continue;
                    }
                }
                messages.push(bytes.freeze());
            }
            Some(message::Union::LoginResponse(_) | message::Union::Hash(_)) => {
                bail!("Direct preview login changed");
            }
            Some(message::Union::Misc(m)) if matches!(m.union, Some(misc::Union::CloseReason(_))) => {
                bail!("Direct preview rejected");
            }
            _ => messages.push(bytes.freeze()),
        }
        if messages.len() > 128 {
            bail!("Too many pending direct messages");
        }
        if let (true, Some(rtt)) = (key, rtt) {
            return Ok(DirectPreview { messages, rtt });
        }
    }
}

async fn run_upgrade_rounds_with<F, Fut>(
    delays_secs: &[u64],
    #[cfg(target_os = "android")] network: &mut tokio::sync::watch::Receiver<()>,
    is_closed: impl Fn() -> bool,
    mut round_fn: F,
) -> Option<(usize, UpgradedDirectStream)>
where
    F: FnMut(usize) -> Fut,
    Fut: std::future::Future<Output = ResultType<RoundAttempt>>,
{
    #[cfg(target_os = "android")]
    let mut wait_for_network = false;
    for (idx, &delay_secs) in delays_secs.iter().enumerate() {
        #[cfg(target_os = "android")]
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(delay_secs)), if !wait_for_network => {}
            result = network.changed() => {
                if result.is_err() {
                    return None;
                }
                wait_for_network = false;
            }
        }
        #[cfg(not(target_os = "android"))]
        if delay_secs > 0 {
            tokio::time::sleep(Duration::from_secs(delay_secs)).await;
        }
        if is_closed() {
            return None;
        }
        #[cfg(target_os = "android")]
        let attempt = tokio::select! {
            biased;
            result = round_fn(idx) => result,
            changed = network.changed() => {
                if changed.is_err() {
                    return None;
                }
                // Drop old sockets and wake the next round without resetting the session budget.
                network.mark_changed();
                continue;
            }
        };
        #[cfg(not(target_os = "android"))]
        let attempt = round_fn(idx).await;
        match attempt {
            Ok(RoundAttempt::Upgraded(upgraded)) => return Some((idx, upgraded)),
            Ok(RoundAttempt::RouteUnavailable(reason)) => {
                log::trace!("Direct upgrade unavailable on this network: {reason}");
                #[cfg(target_os = "android")]
                {
                    wait_for_network = true;
                }
                #[cfg(not(target_os = "android"))]
                return None;
            }
            Ok(RoundAttempt::StopAll(reason)) => {
                log::debug!(
                    "Stopping background direct upgrade on round {}: {}",
                    idx + 1,
                    reason
                );
                return None;
            }
            Err(err) => {
                log::debug!(
                    "Background direct upgrade round {} did not succeed: {}",
                    idx + 1,
                    err
                );
            }
        }
    }
    None
}

pub(crate) fn spawn_background_direct_upgrade(
    probe: tokio::sync::watch::Sender<&'static str>,
    lc: Arc<RwLock<LoginConfigHandler>>,
    peer_id: String,
    rendezvous_server: String,
    key: String,
    token: String,
    password_preset: String,
    expected_secured: bool,
    expected_pk: Option<Vec<u8>>,
) -> (
    mpsc::Receiver<UpgradedDirectStream>,
    DirectUpgradeAbortGuard,
) {
    let (tx, rx) = mpsc::channel(1);
    #[cfg(target_os = "android")]
    let mut network = crate::common::ANDROID_DEFAULT_NETWORK.subscribe();
    let other_server = lc.read().unwrap().other_server.clone();
    let (pure_peer_id, key, token) = if let Some((real_id, _, other_key)) = other_server {
        (real_id, other_key, String::new())
    } else {
        (peer_id, key, token)
    };

    let handle = tokio::spawn(async move {
        #[cfg(target_os = "android")]
        let mut last_probe_network = network.clone();
        #[cfg(not(target_os = "android"))]
        let my_nat_type = crate::get_nat_type(100).await;
        let delays = direct_upgrade_round_delays(cfg!(any(
            target_os = "android",
            target_os = "ios"
        )));
        let escalate_to_symmetric = Arc::new(AtomicBool::new(false));
        // A valid candidate may arrive mid-transfer. Only the I/O loop knows
        // whether it can swap; it drops the receiver as soon as it commits.
        let mut offset = 0;
        while let Some((idx, upgraded)) = run_upgrade_rounds_with(
            &delays[offset..],
            #[cfg(target_os = "android")]
            &mut network,
            || tx.is_closed(),
            |_| {
                #[cfg(target_os = "android")]
                let my_nat_type = {
                    if last_probe_network.has_changed().unwrap_or(true) {
                        last_probe_network.mark_unchanged();
                        escalate_to_symmetric.store(false, Ordering::Release);
                    }
                    crate::common::android_probe_nat_type()
                };
                let escalate_flag = escalate_to_symmetric.clone();
                run_upgrade_round(
                    &probe,
                    &lc,
                    &pure_peer_id,
                    &rendezvous_server,
                    &key,
                    &token,
                    &password_preset,
                    expected_secured,
                    expected_pk.as_deref(),
                    my_nat_type,
                    escalate_flag,
                )
            },
        )
        .await
        {
            offset += idx + 1;
            log::trace!(
                "Background direct {} candidate ready on round {}",
                upgraded.stream_type,
                offset
            );
            if tx.send(upgraded).await.is_err() {
                break;
            }
        }
    });

    (rx, DirectUpgradeAbortGuard::new(handle.abort_handle()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn direct_quality_allows_jitter_but_rejects_a_large_regression() {
        let preview = DirectPreview { messages: vec![], rtt: Duration::from_millis(125) };
        assert!(preview.acceptable(Some(Duration::from_millis(110))));
        assert!(!preview.acceptable(Some(Duration::from_millis(20))));
    }

    #[tokio::test]
    async fn preview_requires_keyframe_and_keeps_following_frames_in_order() {
        use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames, VideoFrame};
        use hbb_common::{socket_client::connect_tcp, tcp};
        let listener = tcp::new_listener("127.0.0.1:0", false).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (peer, far) = tokio::join!(connect_tcp(addr.to_string(), 3000), listener.accept());
        let mut peer = peer.unwrap();
        let (socket, addr) = far.unwrap();
        let mut far = Stream::Tcp(tcp::FramedStream::from(socket, addr));
        let sender = async {
            let probe = far.next_timeout(1000).await.unwrap().unwrap();
            for (pts, key) in [(1, false), (2, true), (3, false)] {
                let mut frame = VideoFrame::new();
                frame.set_h264s(EncodedVideoFrames {
                    frames: vec![EncodedVideoFrame {
                        key, pts, data: vec![1, 2, 3].into(), ..Default::default()
                    }],
                    ..Default::default()
                });
                let mut m = Message::new();
                m.set_video_frame(frame);
                far.send(&m).await.unwrap();
            }
            far.send_raw(probe.to_vec()).await.unwrap();
        };
        let (result, _) = tokio::join!(timeout(2000, preview_video(&mut peer, 0)), sender);
        let frames = result.unwrap().unwrap().messages;
        let stamps: Vec<_> = frames.iter().map(|b| {
            Message::parse_from_bytes(b).unwrap().video_frame().h264s().frames[0].pts
        }).collect();
        assert_eq!(stamps, [2, 3]);
    }

    #[test]
    fn session_end_lock_prevents_a_discarded_candidate_from_locking_the_host() {
        let mut lc = LoginConfigHandler::default();
        lc.config.lock_after_session_end.v = false;
        assert!(allows_candidate_login(&lc));
        lc.config.lock_after_session_end.v = true;
        assert!(!allows_candidate_login(&lc));
    }

    #[test]
    fn should_attempt_background_direct_upgrade_gates_every_condition() {
        assert!(should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            false,
            false,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            true,
            true,
            false,
            false,
            false,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            false,
            false,
            false,
            false,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            true,
            false,
            false,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            true,
            false,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            false,
            true,
            false,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            false,
            false,
            true,
            "192.0.2.10:21116",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            false,
            false,
            false,
            "",
            true
        ));
        assert!(!should_attempt_background_direct_upgrade(
            false,
            true,
            false,
            false,
            false,
            false,
            "192.0.2.10:21116",
            false
        ));
    }

    #[tokio::test]
    async fn direct_upgrade_abort_guard_cancels_task_on_drop() {
        let handle = tokio::spawn(async {
            tokio::time::sleep(Duration::from_secs(60)).await;
        });
        let guard = DirectUpgradeAbortGuard::new(handle.abort_handle());
        drop(guard);
        let err = handle.await.unwrap_err();
        assert!(err.is_cancelled());
    }

    #[test]
    fn upgrade_uses_bounded_backoff_through_the_relay_warning_window() {
        for mobile in [false, true] {
            let schedule = direct_upgrade_round_delays(mobile);
            assert!(schedule[0] <= 3);
            assert!((240..300).contains(&schedule.iter().sum::<u64>()));
            assert!(schedule.iter().all(|delay| *delay <= 60));
        }
        assert!(direct_upgrade_round_delays(true).len() < direct_upgrade_round_delays(false).len());
        assert!(direct_upgrade_symmetric_extra_sockets(true) < SYMMETRIC_UDP_PUNCH_EXTRA_SOCKETS);
        assert_eq!(
            direct_upgrade_symmetric_extra_sockets(false),
            SYMMETRIC_UDP_PUNCH_EXTRA_SOCKETS
        );
    }

    #[tokio::test]
    async fn permanent_auth_error_stops_all_remaining_rounds_immediately() {
        use std::sync::atomic::{AtomicUsize, Ordering};

        for err in [
            super::super::LOGIN_MSG_PASSWORD_WRONG,
            super::super::REQUIRE_2FA,
            super::super::LOGIN_MSG_NO_PASSWORD_ACCESS,
            "Connection not allowed",
        ] {
            let mut lr = base::message_proto::LoginResponse::new();
            lr.set_error(err.to_owned());
            let attempts = AtomicUsize::new(0);
            let res = run_upgrade_rounds_with(
                &[0, 0, 0],
                #[cfg(target_os = "android")]
                &mut crate::common::ANDROID_DEFAULT_NETWORK.subscribe(),
                || false,
                |_| {
                    let lr = lr.clone();
                    attempts.fetch_add(1, Ordering::SeqCst);
                    async move {
                        match classify_upgrade_login_response(lr)? {
                            UpgradeLoginOutcome::PeerInfo(_) => unreachable!(),
                            UpgradeLoginOutcome::StopAll(reason) => {
                                Ok(RoundAttempt::StopAll(reason))
                            }
                        }
                    }
                },
            )
            .await;
            assert!(res.is_none());
            assert_eq!(attempts.load(Ordering::SeqCst), 1);
        }
    }

    #[test]
    fn decode_valid_ipv6_candidate_accepts_global_v6_and_rejects_invalid_endpoints() {
        assert!(decode_valid_ipv6_candidate(&[]).is_none());

        let v6_zero_port: std::net::SocketAddr = "[240e:3a1:1000::88]:0".parse().unwrap();
        assert!(decode_valid_ipv6_candidate(&AddrMangle::encode(v6_zero_port)).is_none());

        let v4_addr: std::net::SocketAddr = "203.0.113.10:21116".parse().unwrap();
        assert!(decode_valid_ipv6_candidate(&AddrMangle::encode(v4_addr)).is_none());

        let valid_v6: std::net::SocketAddr = "[240e:3a1:1000::88]:54321".parse().unwrap();
        assert_eq!(
            decode_valid_ipv6_candidate(&AddrMangle::encode(valid_v6)),
            Some(valid_v6)
        );
    }

    #[test]
    fn reverse_symmetric_upgrade_routing_keeps_asymmetric_to_symmetric_alive_and_stops_dual_symmetric() {
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                true,
                NatType::ASYMMETRIC,
                NatType::SYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::SymmetricHost
        );
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                true,
                NatType::UNKNOWN_NAT,
                NatType::SYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::SymmetricHost
        );
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                true,
                NatType::SYMMETRIC,
                NatType::SYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::DualSymmetricStop
        );
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                true,
                NatType::SYMMETRIC,
                NatType::ASYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::SymmetricClient
        );
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                true,
                NatType::ASYMMETRIC,
                NatType::ASYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::Normal
        );
        assert_eq!(
            decide_upgrade_ipv4_strategy(
                40001,
                true,
                true,
                false,
                NatType::ASYMMETRIC,
                NatType::SYMMETRIC,
            ),
            UpgradeIpv4PunchStrategy::DisabledByPeer
        );
    }

    #[test]
    fn adaptive_tcp_cone_udp_symmetric_escalation_decisions() {
        let asym = NatType::ASYMMETRIC as i32;
        let sym = NatType::SYMMETRIC as i32;
        let unk = NatType::UNKNOWN_NAT as i32;

        // Round 1 starts non-escalated.
        assert_eq!(
            effective_upgrade_request_nat_type(asym, false),
            NatType::ASYMMETRIC
        );
        // No PunchHoleResponse or non-Normal strategy -> do not escalate.
        assert!(!next_round_escalate_to_symmetric(false, asym, None, false));
        assert!(!next_round_escalate_to_symmetric(
            false,
            asym,
            Some(UpgradeIpv4PunchStrategy::SymmetricHost),
            false
        ));
        // Normal UDP succeeded -> do not escalate.
        assert!(!next_round_escalate_to_symmetric(
            false,
            asym,
            Some(UpgradeIpv4PunchStrategy::Normal),
            true
        ));
        // Non-asymmetric my_nat_type -> do not escalate.
        assert!(!next_round_escalate_to_symmetric(
            false,
            unk,
            Some(UpgradeIpv4PunchStrategy::Normal),
            false
        ));
        assert!(!next_round_escalate_to_symmetric(
            false,
            sym,
            Some(UpgradeIpv4PunchStrategy::Normal),
            false
        ));
        // Asymmetric client got Normal PunchHoleResponse (is_udp=true, ASYMMETRIC) and timed out -> escalate!
        assert!(next_round_escalate_to_symmetric(
            false,
            asym,
            Some(UpgradeIpv4PunchStrategy::Normal),
            false
        ));
        // Escalated round sends NatType::SYMMETRIC and routes response to SymmetricClient.
        let req_nat = effective_upgrade_request_nat_type(asym, true);
        assert_eq!(req_nat, NatType::SYMMETRIC);
        assert_eq!(
            decide_upgrade_ipv4_strategy(40001, true, true, true, req_nat, NatType::ASYMMETRIC),
            UpgradeIpv4PunchStrategy::SymmetricClient
        );
        // Latch stays true on subsequent rounds.
        assert!(next_round_escalate_to_symmetric(
            true,
            asym,
            Some(UpgradeIpv4PunchStrategy::SymmetricClient),
            false
        ));
    }

    #[test]
    fn allows_candidate_login_blocks_privacy_mode() {
        let mut lc = LoginConfigHandler::default();
        assert!(allows_candidate_login(&lc));
        lc.config.privacy_mode.v = true;
        assert!(!allows_candidate_login(&lc));
    }
}
