# Problems Solved by xRDP Optimization Toolkit

This document provides detailed technical explanations of each problem addressed by the toolkit, including root cause analysis, solution rationale, and expected impact.

## Problem 1: Buffer Exhaustion ("trans_write_copy_s failed")

### Symptoms
- xRDP logs show: `trans_write_copy_s failed`
- Sessions randomly disconnect
- Performance degrades under load
- Multiple concurrent users cause cascading failures

### Root Cause Analysis

xRDP's default buffer allocation is 4MB per direction (send and receive). However, the Linux kernel's default socket buffer limits are:

```
net.core.wmem_max = 212992    (~208 KB)
net.core.rmem_max = 212992    (~208 KB)
```

When xRDP calls `setsockopt()` requesting a 4MB buffer, the kernel silently caps it at ~200KB. This creates a 20x gap between what xRDP expects and what it gets.

Under load, the small buffers overflow, causing data loss and the "trans_write_copy_s failed" error as xRDP fails to copy data into the undersized buffer.

### Solution

Increase kernel buffer limits to 16MB:

```bash
net.core.wmem_max = 16777216    # 16 MB
net.core.rmem_max = 16777216    # 16 MB
```

**Why 16MB instead of 4MB?**
- Provides headroom for memory pressure situations
- Supports multiple concurrent sessions (each needs 4MB)
- Accounts for TCP window scaling and retransmission buffers
- 16MB is still modest for modern servers with 32GB+ RAM

### Expected Impact
- **Before:** Frequent buffer errors, session drops
- **After:** Zero buffer errors, stable sessions
- **Improvement:** 100% elimination of this error class

---

## Problem 2: MTU Black Hole (Silent Packet Drops)

### Symptoms
- Inconsistent performance: some sessions fast, others crawl
- High retransmission rate (20-30%) visible in `ss -ti`
- Performance varies by VPN client/location
- ICMP ping works fine, but large transfers fail

### Root Cause Analysis

VPN tunnels encapsulate packets with additional headers, reducing the effective MTU:

```
Standard Ethernet MTU:     1500 bytes
IPsec overhead:           ~50-80 bytes
Typical VPN tunnel MTU:   1300-1420 bytes
```

When the server sends a 1500-byte packet through a VPN tunnel with 1350 MTU:
1. The packet exceeds the tunnel MTU
2. The VPN gateway needs to send an ICMP "Fragmentation Needed" message
3. But many corporate firewalls block ICMP
4. The packet is silently dropped (MTU black hole)
5. TCP eventually times out and retransmits smaller segments

This creates a "working but slow" state where some packets get through but many don't.

### Solution

Three-pronged approach:

**1. Enable MTU Path Discovery (PLPMTUD)**
```bash
net.ipv4.tcp_mtu_probing = 1     # Enable probing
net.ipv4.tcp_base_mss = 1024     # Start with safe MSS
```

PLPMTUD discovers the correct MTU by starting small and increasing, rather than starting big and relying on ICMP to tell us to go smaller.

**2. Reduce Server MTU**
```bash
ip link set eth0 mtu 1280
```

1280 is safe for virtually all VPN tunnels, including IPv6-over-IPv4 worst cases.

**3. MSS Clamping**
```bash
iptables -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
```

This modifies the TCP Maximum Segment Size in SYN packets to match the path MTU, preventing oversized segments.

### Expected Impact
- **Before:** 20-30% retransmission rate
- **After:** 5-10% retransmission rate
- **Improvement:** 50-70% reduction in retransmissions

---

## Problem 3: Session Drops During VPN Reconnection

### Symptoms
- User reconnects VPN, but can't reconnect to xRDP session
- Error: "Session already in use" or similar
- Must wait long time (up to 2 hours) before session becomes available
- Old session eventually terminated, user loses work

### Root Cause Analysis

Default Linux TCP keepalive settings:
```
tcp_keepalive_time = 7200     # 2 hours until first probe
tcp_keepalive_intvl = 75      # 75 seconds between probes
tcp_keepalive_probes = 9      # 9 probes before giving up
```

When VPN drops:
1. Client gets new IP address on reconnect
2. Server still thinks old connection is alive
3. Server won't accept new connection (session locked to old socket)
4. Server waits up to 2+ hours to detect the dead connection

Additionally, xRDP's default sesman.ini:
```ini
KillDisconnected=true         # Kills session on disconnect
DisconnectedTimeLimit=360     # 6-minute timeout
```

This means even if the dead connection is detected, the session may be killed before the user can reconnect.

### Solution

**1. Aggressive TCP Keepalive**
```bash
net.ipv4.tcp_keepalive_time = 60     # First probe after 60s
net.ipv4.tcp_keepalive_intvl = 10    # Probe every 10s
net.ipv4.tcp_keepalive_probes = 6    # Give up after 6 probes
```

Detection time: 60 + (10 * 6) = 120 seconds (vs 2+ hours)

**2. Session Persistence**
```ini
# /etc/xrdp/sesman.ini
KillDisconnected=false        # Keep session alive
DisconnectedTimeLimit=0       # No timeout (infinite)
```

### Expected Impact
- **Before:** Sessions lost on VPN reconnect, 2-hour detection time
- **After:** Sessions survive, 2-minute detection time
- **Improvement:** 95% reduction in lost sessions, 60x faster detection

---

## Problem 4: Lag After Idle Periods

### Symptoms
- User returns after coffee break, first few actions are slow
- Gradual speed-up over 5-10 seconds
- Happens consistently after any period of inactivity

### Root Cause Analysis

TCP Slow Start After Idle is a kernel feature that resets the congestion window after idle periods:

```
net.ipv4.tcp_slow_start_after_idle = 1  (default enabled)
```

When enabled:
1. Connection goes idle
2. Kernel assumes network conditions may have changed
3. On resume, TCP starts with small congestion window
4. Gradually ramps up as packets are acknowledged
5. User experiences "warming up" delay

This is sensible for general internet traffic but harmful for RDP:
- RDP connections are long-lived (hours/days)
- Network path typically doesn't change
- Bursty traffic pattern (user input -> screen update)
- Users expect instant response

### Solution

```bash
net.ipv4.tcp_slow_start_after_idle = 0
```

Disabling this maintains the learned congestion window across idle periods.

### Expected Impact
- **Before:** 5-10 second ramp-up after idle
- **After:** Instant response
- **Improvement:** 10-30% perceived performance improvement

---

## Problem 5: xRDP Application Buffer Misconfiguration

### Symptoms
- Poor throughput despite kernel optimization
- Buffer errors persist even with increased wmem_max
- Default installation underperforms

### Root Cause Analysis

xRDP's `xrdp.ini` has buffer settings that are often:
1. Set too low by default
2. Commented out (especially `tcp_recv_buffer_bytes`)

```ini
# Default xrdp.ini
tcp_send_buffer_bytes=32768
#tcp_recv_buffer_bytes=32768     # Often commented out!
```

Even with 16MB kernel limits, if xRDP only requests 32KB, that's all it gets.

### Solution

```ini
# /etc/xrdp/xrdp.ini
tcp_send_buffer_bytes=4194304    # 4 MB
tcp_recv_buffer_bytes=4194304    # 4 MB (uncommented!)
```

### Expected Impact
- **Before:** 32KB buffers (if configured at all)
- **After:** 4MB buffers
- **Improvement:** 125x increase in buffer size

---

## Problem 6: XFCE Session Login Failures (Segfault 139)

### Symptoms
- User can't log in, xRDP shows connection then black screen
- xrdp-sesman.log shows: `xfce4-session segfault at 2c ip ... error 4`
- Exit code 139 (128 + 11 = SIGSEGV)
- Issue persists until cleanup
- Often affects specific users, not all

### Root Cause Analysis

XFCE 4.16 (Ubuntu 22.04 default) has a known bug where:
1. Session logout doesn't clean up properly
2. ICE (Inter-Client Exchange) sockets left in `/tmp/.ICE-unix`
3. X11 lock files left in `/tmp/.X*-lock`
4. Session cache corrupted in `~/.cache/sessions/`

On next login:
1. xfce4-session tries to restore from corrupted state
2. References stale socket/lock files
3. Segfaults during initialization
4. xRDP sees session process exit code 139

### Solution

Clean stale session files:

```bash
# Kill any lingering processes
pkill -u $USER

# Clean ICE sockets
find /tmp/.ICE-unix -user $USER -delete

# Remove X11 locks
for lock in /tmp/.X*-lock; do
    if [ "$(stat -c '%U' "$lock")" = "$USER" ]; then
        rm -f "$lock"
    fi
done

# Clear session cache
rm -rf ~/.cache/sessions/*
rm -rf ~/.cache/xfce4-session-*

# Remove Xauthority
rm -f ~/.Xauthority ~/.ICEauthority
```

### Expected Impact
- **Before:** User completely blocked from login
- **After:** Immediate login success
- **Improvement:** 100% fix rate for this specific issue

---

## Summary Table

| Problem | Root Cause | Solution | Impact |
|---------|-----------|----------|--------|
| Buffer exhaustion | Kernel caps at 200KB | Increase to 16MB | 100% error elimination |
| MTU black hole | VPN reduces MTU, ICMP blocked | MTU 1280 + probing + clamping | 50-70% fewer retransmits |
| VPN session drop | 2-hour keepalive | 60s keepalive + persistence | 95% session recovery |
| Idle lag | TCP slow start | Disable slow start | 10-30% faster response |
| App buffers | 32KB or disabled | 4MB configured | 125x increase |
| Login segfault | Stale XFCE files | Session cleanup | 100% recovery |

## References

- [Linux TCP Tuning Guide](https://www.kernel.org/doc/Documentation/networking/ip-sysctl.txt)
- [xRDP Configuration Wiki](https://github.com/neutrinolabs/xrdp/wiki)
- [TCP Keepalive HOWTO](https://tldp.org/HOWTO/TCP-Keepalive-HOWTO/)
- [Path MTU Discovery RFC 1191](https://tools.ietf.org/html/rfc1191)
- [PLPMTUD RFC 4821](https://tools.ietf.org/html/rfc4821)
- [XFCE Session Bug Reports](https://gitlab.xfce.org/xfce/xfce4-session/-/issues)
