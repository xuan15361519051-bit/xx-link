package com.carriez.flutter_hbb

internal data class VpnNetworkCandidate(
    val interfaceName: String?,
    val dnsServers: List<String>,
    val domains: String?,
    val ipv4Addresses: List<String>,
    val isActiveNetwork: Boolean = false,
)

private val EXCLUDED_VPN_INTERFACE_TOKENS = arrayOf(
    "rmnet",
    "ccmni",
    "pdp_ip",
    "clat",
    "seth_lte",
    "epdg",
    "wlan",
    "eth",
    "wwan",
    "swlan",
    "usb",
    "rndis",
)

private val KNOWN_OTHER_VPN_INTERFACE_TOKENS = arrayOf(
    "clash",
    "mihomo",
    "sing-box",
    "singbox",
    "v2ray",
    "wireguard",
    "wg",
    "netbird",
    "zerotier",
)

internal fun isTailscaleCgnatIpv4(raw: String): Boolean {
    val trimmed = raw.trim()
    if (trimmed.isEmpty() || trimmed == "100.100.100.100") return false
    val parts = trimmed.split('.')
    if (parts.size != 4) return false
    val octets = IntArray(4)
    for (i in 0 until 4) {
        val part = parts[i]
        if (part.isEmpty() || part.length > 3) return false
        if (part.length > 1 && part[0] == '0') return false
        val value = part.toIntOrNull() ?: return false
        if (value !in 0..255) return false
        octets[i] = value
    }
    return octets[0] == 100 && octets[1] in 64..127
}

internal fun hasTailscaleSearchDomain(domains: String?): Boolean {
    if (domains.isNullOrBlank()) return false
    return domains
        .lowercase()
        .split(',', ';', ' ', '\t', '\n', '\r')
        .map { it.trim().trimEnd('.') }
        .any { token -> token == "ts.net" || token.endsWith(".ts.net") }
}

internal fun selectPreferredTailscaleIpv4(candidates: List<VpnNetworkCandidate>): String? {
    var bestIp: String? = null
    var bestScore = Int.MIN_VALUE

    for (candidate in candidates) {
        val validIp = candidate.ipv4Addresses.firstOrNull { isTailscaleCgnatIpv4(it) } ?: continue
        val lowerIface = candidate.interfaceName?.trim()?.lowercase().orEmpty()
        val isTailscaleIface = lowerIface.startsWith("tailscale") || lowerIface.contains("tailscale")
        val hasMagicDns = candidate.dnsServers.any { it.trim() == "100.100.100.100" }
        val hasTsDomain = hasTailscaleSearchDomain(candidate.domains)
        val hasTailscaleMarker = isTailscaleIface || hasMagicDns || hasTsDomain

        if (!hasTailscaleMarker) {
            if (EXCLUDED_VPN_INTERFACE_TOKENS.any { lowerIface.contains(it) }) {
                continue
            }
            if (KNOWN_OTHER_VPN_INTERFACE_TOKENS.any { token ->
                    lowerIface == token || lowerIface.startsWith(token) || lowerIface.contains(token)
                }
            ) {
                continue
            }
        }

        var score = 0
        if (isTailscaleIface) score += 1000
        if (hasMagicDns) score += 500
        if (hasTsDomain) score += 300
        if (candidate.isActiveNetwork) score += 10

        if (score > bestScore) {
            bestScore = score
            bestIp = validIp.trim()
        }
    }

    return bestIp
}
