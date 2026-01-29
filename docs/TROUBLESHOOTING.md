# Troubleshooting Guide

Common issues and their solutions when running xRDP, especially over VPN connections.

## Quick Diagnosis

Run the analyzer to get an overview of your configuration:

```bash
sudo ./xrdp-ultimate-optimizer.sh --analyze --local
```

This will show you which settings are optimal, which need attention, and which are problematic.

---

## Error: "trans_write_copy_s failed"

### Symptoms
- Errors in xrdp.log: `trans_write_copy_s failed`
- Sessions disconnect randomly
- More common under load

### Cause
TCP socket buffer exhaustion. xRDP requests 4MB buffers but kernel defaults to ~200KB.

### Solution

```bash
# Check current buffer limits
sysctl net.core.wmem_max net.core.rmem_max

# If below 16777216, apply buffer optimization
sudo ./xrdp-ultimate-optimizer.sh --apply-buffers --local
```

### Verification

```bash
# After fix, should show 16777216
sysctl net.core.wmem_max net.core.rmem_max
```

---

## Sessions Drop When VPN Reconnects

### Symptoms
- User disconnects VPN momentarily
- After reconnecting VPN, can't access xRDP session
- Error: "session already in use"
- Must wait long time before session available

### Cause
1. Default TCP keepalive is 2 hours, so server doesn't detect dead connection
2. Session may be killed by `KillDisconnected=true`

### Solution

```bash
# Apply VPN resilience settings
sudo ./xrdp-ultimate-optimizer.sh --apply-vpn --local
```

### Verification

```bash
# Keepalive should be 60/10/6
sysctl net.ipv4.tcp_keepalive_time
sysctl net.ipv4.tcp_keepalive_intvl
sysctl net.ipv4.tcp_keepalive_probes

# Session persistence should be enabled
grep -E '(KillDisconnected|DisconnectedTimeLimit)' /etc/xrdp/sesman.ini
# Expected: KillDisconnected=false, DisconnectedTimeLimit=0
```

---

## User Can't Log In (Black Screen, Segfault 139)

### Symptoms
- User connects, sees connection progress, then black screen
- xrdp-sesman.log shows: `xfce4-session segfault`
- Exit code 139 (SIGSEGV)
- Other users can log in fine

### Cause
XFCE 4.16 bug leaves corrupted session files that prevent new logins.

### Solution

```bash
# Clean the affected user's session
sudo ./xrdp-ultimate-optimizer.sh --cleanup USERNAME --local

# Example
sudo ./xrdp-ultimate-optimizer.sh --cleanup pod01 --local
```

### Manual Cleanup (if script unavailable)

```bash
USER="pod01"

# Kill user processes
pkill -u $USER

# Clean ICE sockets
find /tmp/.ICE-unix -user $USER -delete 2>/dev/null

# Remove X11 locks
for lock in /tmp/.X*-lock; do
    if [ "$(stat -c '%U' "$lock" 2>/dev/null)" = "$USER" ]; then
        rm -f "$lock"
    fi
done

# Clear cache
rm -rf ~$USER/.cache/sessions/*
rm -f ~$USER/.Xauthority
rm -f ~$USER/.ICEauthority
```

---

## Slow Performance After Idle

### Symptoms
- After coffee break, first actions are sluggish
- Gradually speeds up over 5-10 seconds
- Happens consistently after any idle period

### Cause
TCP slow start after idle is enabled by default.

### Solution

```bash
# Check current setting
sysctl net.ipv4.tcp_slow_start_after_idle

# If 1, disable it (included in --apply-buffers)
sudo sysctl -w net.ipv4.tcp_slow_start_after_idle=0

# Make permanent
echo "net.ipv4.tcp_slow_start_after_idle = 0" | sudo tee -a /etc/sysctl.d/99-xrdp-buffers.conf
sudo sysctl -p /etc/sysctl.d/99-xrdp-buffers.conf
```

---

## High Retransmission Rate / Slow Speed

### Symptoms
- Performance is inconsistent
- Some sessions fast, others slow
- `ss -ti` shows high retransmission count

### Diagnosis

```bash
# Check retransmission rate
ss -ti state established '( sport = :3389 )' | grep -oP 'retrans:\K[0-9/]+'

# High numbers (>10%) indicate MTU issues
```

### Cause
MTU black hole - packets too large for VPN tunnel are silently dropped.

### Solution

```bash
# Apply MTU optimizations
sudo ./xrdp-ultimate-optimizer.sh --apply-mtu --local
```

### Manual Fix

```bash
# Reduce MTU
sudo ip link set eth0 mtu 1280

# Add MSS clamping
sudo iptables -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

# Enable MTU probing
sudo sysctl -w net.ipv4.tcp_mtu_probing=1
```

---

## xRDP Service Won't Start

### Symptoms
- `systemctl status xrdp` shows failed
- Can't connect at all

### Diagnosis

```bash
# Check service status
systemctl status xrdp
systemctl status xrdp-sesman

# Check logs
journalctl -u xrdp -n 50
journalctl -u xrdp-sesman -n 50
```

### Common Causes

**1. Port 3389 in use**
```bash
# Check what's using port 3389
ss -tlnp | grep 3389

# Kill conflicting process or change xrdp port
# In /etc/xrdp/xrdp.ini: port=3390
```

**2. Certificate permissions**
```bash
# Add xrdp to ssl-cert group
sudo usermod -a -G ssl-cert xrdp
sudo systemctl restart xrdp
```

**3. Configuration syntax error**
```bash
# Test config files
sudo xrdp --config /etc/xrdp/xrdp.ini --nodaemon
# Look for error messages

# Restore from backup if needed
sudo cp /var/backups/xrdp-optimizer/*/xrdp.ini /etc/xrdp/xrdp.ini
```

---

## "MaxSessions" Limit Reached

### Symptoms
- New users can't connect
- Error: "max sessions reached"
- Existing sessions work fine

### Diagnosis

```bash
# Check current sessions
who | wc -l

# Check MaxSessions setting
grep MaxSessions /etc/xrdp/sesman.ini
```

### Solution

```bash
# Increase MaxSessions
sudo sed -i 's/^MaxSessions=.*/MaxSessions=50/' /etc/xrdp/sesman.ini
sudo systemctl restart xrdp-sesman
```

---

## Display Number Exhaustion

### Symptoms
- Error about display numbers
- Can't start new sessions

### Diagnosis

```bash
# List used display numbers
ls /tmp/.X*-lock 2>/dev/null

# Check for orphaned displays
find /tmp/.X11-unix -type s
```

### Solution

```bash
# Clean orphaned displays (for users not logged in)
for lock in /tmp/.X*-lock; do
    display=$(basename "$lock" | sed 's/\.X\(.*\)-lock/:\1/')
    user=$(stat -c '%U' "$lock" 2>/dev/null)
    if ! who | grep -q "$user"; then
        rm -f "$lock"
        rm -f "/tmp/.X11-unix/X${display#:}"
    fi
done
```

---

## Memory Issues Under Load

### Symptoms
- Server runs out of memory with many users
- OOM killer terminates sessions
- Swap usage spikes

### Diagnosis

```bash
# Check memory usage
free -h

# Check per-process memory
ps aux --sort=-%mem | head -20

# Check xRDP session memory
ps aux | grep Xvnc
```

### Solutions

**1. Increase swap**
```bash
# Add 8GB swap file
sudo fallocate -l 8G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

**2. Optimize swappiness for interactive use**
```bash
sudo sysctl -w vm.swappiness=10
echo "vm.swappiness = 10" | sudo tee -a /etc/sysctl.d/99-xrdp-memory.conf
```

**3. Reduce buffer sizes if memory-constrained**
```bash
# Use 8MB instead of 16MB
sudo sysctl -w net.core.wmem_max=8388608
sudo sysctl -w net.core.rmem_max=8388608
```

---

## Clipboard Not Working

### Symptoms
- Copy/paste between local and remote doesn't work
- Works within remote session

### Diagnosis

```bash
# Check if xclip is installed
which xclip

# Check clipboard channel in xrdp.ini
grep -i clip /etc/xrdp/xrdp.ini
```

### Solution

```bash
# Install xclip
sudo apt install xclip

# Ensure clipboard channel is enabled in xrdp.ini
# channel.cliprdr=true (should be default)

# Restart xRDP
sudo systemctl restart xrdp
```

---

## Sound Not Working

### Symptoms
- No audio in remote session
- Audio works locally on server

### Diagnosis

```bash
# Check if PulseAudio module is loaded
pactl list modules | grep xrdp
```

### Solution

```bash
# Install xrdp PulseAudio module
sudo apt install pulseaudio-module-xrdp

# Restart session (logout/login)
```

Note: Sound over RDP adds bandwidth requirements.

---

## Getting Help

If these solutions don't resolve your issue:

1. **Collect diagnostics**
   ```bash
   ./xrdp-ultimate-optimizer.sh --analyze --local > diagnostics.txt
   journalctl -u xrdp -n 100 >> diagnostics.txt
   journalctl -u xrdp-sesman -n 100 >> diagnostics.txt
   ```

2. **Check xRDP logs**
   - `/var/log/xrdp.log`
   - `/var/log/xrdp-sesman.log`

3. **Check system logs**
   - `dmesg | grep -i xrdp`
   - `journalctl -xe`

4. **Search issues**
   - [xRDP GitHub Issues](https://github.com/neutrinolabs/xrdp/issues)
   - This toolkit's issue tracker

5. **Open an issue** with:
   - Diagnostics output
   - Relevant log excerpts
   - Steps to reproduce
   - System info (Ubuntu version, xRDP version)
