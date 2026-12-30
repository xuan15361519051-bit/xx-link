package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TailscaleNetworkSelectorTest {

    @Test
    fun prefersTailscaleOverActiveClashAndWireGuardCgnatVpns() {
        val candidates = listOf(
            VpnNetworkCandidate(
                interfaceName = "tun0",
                dnsServers = listOf("1.1.1.1"),
                domains = "local",
                ipv4Addresses = listOf("100.64.0.2"),
                isActiveNetwork = true,
            ),
            VpnNetworkCandidate(
                interfaceName = "wg0",
                dnsServers = listOf("10.0.0.1"),
                domains = null,
                ipv4Addresses = listOf("100.65.1.10"),
                isActiveNetwork = false,
            ),
            VpnNetworkCandidate(
                interfaceName = "tun1",
                dnsServers = listOf("100.100.100.100"),
                domains = "tail12345.ts.net",
                ipv4Addresses = listOf("100.101.20.30"),
                isActiveNetwork = false,
            ),
        )

        assertEquals("100.101.20.30", selectPreferredTailscaleIpv4(candidates))
    }

    @Test
    fun prefersTailscaleInterfaceNameAndTsNetDomainSignals() {
        val candidates = listOf(
            VpnNetworkCandidate(
                interfaceName = "tun0",
                dnsServers = listOf("8.8.8.8"),
                domains = null,
                ipv4Addresses = listOf("100.64.10.2"),
                isActiveNetwork = true,
            ),
            VpnNetworkCandidate(
                interfaceName = "tailscale0",
                dnsServers = emptyList(),
                domains = null,
                ipv4Addresses = listOf("100.88.44.12"),
                isActiveNetwork = false,
            ),
        )

        assertEquals("100.88.44.12", selectPreferredTailscaleIpv4(candidates))

        val domainOnlyCandidates = listOf(
            VpnNetworkCandidate(
                interfaceName = "tun0",
                dnsServers = listOf("9.9.9.9"),
                domains = "corp.internal",
                ipv4Addresses = listOf("100.64.10.2"),
                isActiveNetwork = true,
            ),
            VpnNetworkCandidate(
                interfaceName = "tun2",
                dnsServers = emptyList(),
                domains = "my-tailnet.ts.net",
                ipv4Addresses = listOf("100.92.5.6"),
                isActiveNetwork = false,
            ),
        )

        assertEquals("100.92.5.6", selectPreferredTailscaleIpv4(domainOnlyCandidates))
    }

    @Test
    fun returnsNullWhenOnlyOtherVpnsOrNonCgnatAddressesExist() {
        val clashAndWgOnly = listOf(
            VpnNetworkCandidate(
                interfaceName = "clash",
                dnsServers = listOf("198.18.0.2"),
                domains = null,
                ipv4Addresses = listOf("100.64.0.1"),
                isActiveNetwork = true,
            ),
            VpnNetworkCandidate(
                interfaceName = "wg0",
                dnsServers = listOf("1.1.1.1"),
                domains = null,
                ipv4Addresses = listOf("100.64.2.9"),
                isActiveNetwork = false,
            ),
            VpnNetworkCandidate(
                interfaceName = "rmnet_data0",
                dnsServers = emptyList(),
                domains = null,
                ipv4Addresses = listOf("100.70.1.2"),
                isActiveNetwork = false,
            ),
            VpnNetworkCandidate(
                interfaceName = "tun0",
                dnsServers = listOf("100.100.100.100"),
                domains = "tail.ts.net",
                ipv4Addresses = listOf("100.100.100.100", "192.168.1.10"),
                isActiveNetwork = false,
            ),
        )

        assertNull(selectPreferredTailscaleIpv4(clashAndWgOnly))
        assertNull(selectPreferredTailscaleIpv4(emptyList()))
    }

    @Test
    fun allowsGenericTunFallbackWhenMagicDnsDisabled() {
        val candidates = listOf(
            VpnNetworkCandidate(
                interfaceName = "tun0",
                dnsServers = listOf("1.1.1.1"),
                domains = null,
                ipv4Addresses = listOf("100.77.88.99"),
                isActiveNetwork = true,
            ),
        )

        assertEquals("100.77.88.99", selectPreferredTailscaleIpv4(candidates))
    }
}
