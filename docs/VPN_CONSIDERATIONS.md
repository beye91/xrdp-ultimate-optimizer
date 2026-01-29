# VPN-Specific Considerations

This document covers special considerations when running xRDP over various VPN solutions.

## General VPN Challenges

All VPN tunnels introduce:

1. **Reduced MTU** - Encapsulation headers consume bytes
2. **Added Latency** - Encryption and routing overhead
3. **Connection Instability** - Tunnel drops and reconnections
4. **ICMP Filtering** - Path MTU discovery may not work

## Cisco AnyConnect

### Typical Configuration

```
Client MTU:        1406 bytes (with DTLS)
Client MTU:        1300 bytes (TLS fallback)
Encapsulation:     TLS or DTLS over UDP/443
```

### Specific Issues

1. **Split Tunneling** - If enabled, RDP traffic may bypass VPN
2. **DTLS Fallback** - Falling back to TLS reduces MTU further
3. **Reconnect Behavior** - AnyConnect aggressively reconnects, but gets new IP

### Recommended Settings

```bash
# Server MTU (safe for both DTLS and TLS modes)
ip link set eth0 mtu 1200

# Keepalive (detect dead connections during reconnect)
net.ipv4.tcp_keepalive_time = 60
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 6
```

### Verification

Check client MTU from AnyConnect:
1. Click gear icon in AnyConnect
2. Go to Statistics tab
3. Look for "MTU" value

If MTU is below 1300, use more aggressive server MTU (1100-1200).

---

## OpenVPN

### Typical Configuration

```
Default MTU:       1500 (can be configured)
Effective MTU:     ~1400-1450 (after encapsulation)
Encapsulation:     UDP or TCP, with TLS
```

### Specific Issues

1. **TCP over TCP** - Using TCP mode with xRDP creates TCP-over-TCP, causing retransmission amplification
2. **Fragment Directive** - `fragment` directive may not work with all firewalls
3. **mssfix** - May not be set correctly by default

### Recommended Server Config (OpenVPN side)

```
# In server.conf
mssfix 1200
fragment 1200
tun-mtu 1400
```

### Recommended xRDP Settings

```bash
# Slightly larger MTU OK since OpenVPN handles fragmentation
ip link set tun0 mtu 1280
```

---

## WireGuard

### Typical Configuration

```
Default MTU:       1420 bytes (IPv4)
Default MTU:       1400 bytes (IPv6)
Encapsulation:     UDP only, very efficient
```

### Specific Issues

1. **Stateless Protocol** - No "connection" to drop, but handshake may fail
2. **Roaming** - WireGuard handles roaming well, but firewall may not
3. **Minimal Overhead** - Can use larger MTU than most VPNs

### Recommended Settings

```bash
# WireGuard is efficient, 1280 is conservative
ip link set wg0 mtu 1320

# Or match WireGuard default
ip link set eth0 mtu 1400
```

---

## GlobalProtect (Palo Alto)

### Typical Configuration

```
Default MTU:       Varies by policy
Encapsulation:     IPsec or SSL
```

### Specific Issues

1. **HIP Checks** - Host Information Profile checks may disconnect users
2. **Gateway Selection** - Users may route through different gateways
3. **Session Timeout** - Aggressive timeout policies

### Recommended Settings

```bash
# Conservative MTU
ip link set eth0 mtu 1200

# Faster keepalive for session timeout issues
net.ipv4.tcp_keepalive_time = 30
net.ipv4.tcp_keepalive_intvl = 5
net.ipv4.tcp_keepalive_probes = 6
```

---

## Zscaler / Cloud Proxies

### Typical Configuration

```
Method:            Proxy-based, not traditional VPN
MTU:               Standard (1500), but proxy adds latency
```

### Specific Issues

1. **Not a VPN** - Traffic proxied, not tunneled
2. **SSL Inspection** - May cause certificate issues
3. **Latency** - Cloud proxy adds significant latency

### Recommended Settings

```bash
# Standard MTU is usually fine
ip link set eth0 mtu 1500

# Longer keepalive due to proxy timeouts
net.ipv4.tcp_keepalive_time = 120
```

---

## General Recommendations

### MTU Selection Guide

```
VPN Type              Recommended Server MTU
─────────────────────────────────────────────
Cisco AnyConnect      1200
OpenVPN (UDP)         1280
OpenVPN (TCP)         1200 (extra conservative)
WireGuard             1320
IPsec (IKEv2)         1200
GlobalProtect         1200
Unknown VPN           1200 (safe default)
```

### Diagnostic Commands

```bash
# Check current MTU
ip link show

# Test MTU path discovery
ping -M do -s 1272 target.server.com

# If ping succeeds at 1272, path MTU is at least 1300
# (1272 payload + 8 ICMP + 20 IP = 1300)

# Monitor retransmissions (high = MTU issues)
ss -ti state established | grep retrans

# Check for packet fragmentation
netstat -s | grep -i fragment
```

### Troubleshooting VPN Issues

**Symptom: Intermittent disconnects**
```bash
# Check if keepalive is detecting dead connections
journalctl -u xrdp-sesman | grep -i "keepalive\|timeout"

# Solution: Reduce keepalive time
sysctl -w net.ipv4.tcp_keepalive_time=30
```

**Symptom: Slow initial connection**
```bash
# May be MTU black hole during handshake
# Test with smaller initial MSS
iptables -t mangle -A OUTPUT -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1200
```

**Symptom: Good speed then sudden drops**
```bash
# Likely buffer exhaustion under load
# Verify buffer sizes
sysctl net.core.wmem_max net.core.rmem_max

# Should be at least 16777216 (16 MB)
```

**Symptom: Can connect but can't reconnect**
```bash
# Old session not being cleaned up
# Check session persistence settings
grep -E '(KillDisconnected|DisconnectedTimeLimit)' /etc/xrdp/sesman.ini

# Should be:
# KillDisconnected=false
# DisconnectedTimeLimit=0
```

---

## VPN-Aware Architecture

For high-availability deployments over VPN:

```
                          Load Balancer
                               |
                    ┌──────────┴──────────┐
                    |                      |
              xRDP Server 1          xRDP Server 2
              (Active)               (Standby)
                    |                      |
                    └──────────┬──────────┘
                               |
                         Session Store
                         (Redis/DB)
```

### Considerations

1. **Session Affinity** - Route user to same server on reconnect
2. **Session Sharing** - Store session state externally
3. **Health Checks** - Monitor from VPN perspective
4. **Failover** - Handle server failure gracefully

---

## Testing VPN Resilience

### Test 1: VPN Disconnect/Reconnect

1. Connect to xRDP session
2. Open terminal, run: `while true; do date; sleep 5; done`
3. Disconnect VPN
4. Wait 30 seconds
5. Reconnect VPN
6. Reconnect to xRDP
7. Verify session resumed with terminal still running

### Test 2: Extended Idle

1. Connect to xRDP session
2. Leave idle for 30 minutes
3. Return and type
4. Verify instant response (no slow start lag)

### Test 3: Heavy Load During VPN Fluctuation

1. Connect 10+ users
2. Have users do active work
3. Introduce VPN latency (using tc netem)
4. Verify sessions remain stable

---

## References

- [Cisco AnyConnect Administrator Guide](https://www.cisco.com/c/en/us/support/security/anyconnect-secure-mobility-client/)
- [OpenVPN MTU Settings](https://community.openvpn.net/openvpn/wiki/Openvpn24ManPage)
- [WireGuard Protocol](https://www.wireguard.com/protocol/)
- [RFC 4821 - Path MTU Discovery](https://tools.ietf.org/html/rfc4821)
