#!/bin/bash
#
# health-check.sh - Server health check for xRDP readiness
#
# Validates server configuration and resources before multi-user xRDP sessions.
# Run this before training sessions or high-load periods.
#
# Usage: health-check.sh [expected_users]
# Example: health-check.sh 15
#
# Can be run locally on the server or remotely via SSH.
#

set -e

# Configuration
EXPECTED_USERS="${1:-10}"
MAX_SESSIONS="${MAX_SESSIONS:-50}"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

# Counters
PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

print_header() {
    echo ""
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}${BOLD}         xRDP Server Health Check${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════${NC}"
    echo ""
}

print_section() {
    echo ""
    echo -e "${YELLOW}▶ $1${NC}"
    echo "──────────────────────────────────────────────────────────────"
}

check_pass() {
    echo -e "  ${GREEN}✓${NC} $1"
    ((PASS_COUNT++))
}

check_warn() {
    echo -e "  ${YELLOW}⚠${NC} $1"
    ((WARN_COUNT++))
}

check_fail() {
    echo -e "  ${RED}✗${NC} $1"
    ((FAIL_COUNT++))
}

# Header
print_header
echo "Expected users: ${EXPECTED_USERS}"
echo "Max sessions allowed: ${MAX_SESSIONS}"
echo "Hostname: $(hostname)"
echo "Date: $(date)"

# =============================================================================
# Section 1: xRDP Services
# =============================================================================
print_section "xRDP Services"

XRDP_STATUS=$(systemctl is-active xrdp 2>/dev/null || echo "inactive")
SESMAN_STATUS=$(systemctl is-active xrdp-sesman 2>/dev/null || echo "inactive")

if [[ "$XRDP_STATUS" == "active" ]]; then
    check_pass "xrdp service is running"
else
    check_fail "xrdp service is ${XRDP_STATUS}"
fi

if [[ "$SESMAN_STATUS" == "active" ]]; then
    check_pass "xrdp-sesman service is running"
else
    check_fail "xrdp-sesman service is ${SESMAN_STATUS}"
fi

# =============================================================================
# Section 2: Optimization Settings
# =============================================================================
print_section "Optimization Settings"

# Buffer sizes
WMEM=$(sysctl -n net.core.wmem_max 2>/dev/null)
RMEM=$(sysctl -n net.core.rmem_max 2>/dev/null)

if [[ -n "$WMEM" && "$WMEM" -ge 16777216 ]]; then
    check_pass "wmem_max: $(numfmt --to=iec $WMEM) (optimal)"
elif [[ -n "$WMEM" && "$WMEM" -ge 4194304 ]]; then
    check_warn "wmem_max: $(numfmt --to=iec $WMEM) (acceptable)"
else
    check_fail "wmem_max: ${WMEM:-unknown} (too low, need 16MB)"
fi

if [[ -n "$RMEM" && "$RMEM" -ge 16777216 ]]; then
    check_pass "rmem_max: $(numfmt --to=iec $RMEM) (optimal)"
elif [[ -n "$RMEM" && "$RMEM" -ge 4194304 ]]; then
    check_warn "rmem_max: $(numfmt --to=iec $RMEM) (acceptable)"
else
    check_fail "rmem_max: ${RMEM:-unknown} (too low, need 16MB)"
fi

# MTU probing
MTU_PROBING=$(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null)
if [[ "$MTU_PROBING" == "1" ]]; then
    check_pass "tcp_mtu_probing: enabled"
else
    check_warn "tcp_mtu_probing: disabled"
fi

# Slow start
SLOW_START=$(sysctl -n net.ipv4.tcp_slow_start_after_idle 2>/dev/null)
if [[ "$SLOW_START" == "0" ]]; then
    check_pass "tcp_slow_start_after_idle: disabled (optimal)"
else
    check_warn "tcp_slow_start_after_idle: enabled"
fi

# Session persistence
KILL_DISCONNECTED=$(grep -E '^KillDisconnected' /etc/xrdp/sesman.ini 2>/dev/null | cut -d= -f2 | tr -d ' ')
DISCONNECT_LIMIT=$(grep -E '^DisconnectedTimeLimit' /etc/xrdp/sesman.ini 2>/dev/null | cut -d= -f2 | tr -d ' ')

if [[ "$KILL_DISCONNECTED" == "false" ]]; then
    check_pass "KillDisconnected: false (sessions persist)"
else
    check_warn "KillDisconnected: ${KILL_DISCONNECTED:-unknown}"
fi

if [[ "$DISCONNECT_LIMIT" == "0" ]]; then
    check_pass "DisconnectedTimeLimit: infinite"
else
    check_warn "DisconnectedTimeLimit: ${DISCONNECT_LIMIT:-unknown}s"
fi

# Keepalive
KEEPALIVE=$(sysctl -n net.ipv4.tcp_keepalive_time 2>/dev/null)
if [[ -n "$KEEPALIVE" && "$KEEPALIVE" -le 120 ]]; then
    check_pass "tcp_keepalive_time: ${KEEPALIVE}s (VPN-optimized)"
else
    check_warn "tcp_keepalive_time: ${KEEPALIVE:-unknown}s (recommend 60s)"
fi

# =============================================================================
# Section 3: System Resources
# =============================================================================
print_section "System Resources"

# CPU
CPU_CORES=$(nproc)
CPU_LOAD=$(cat /proc/loadavg | cut -d' ' -f1)

if [[ "$CPU_CORES" -ge "$EXPECTED_USERS" ]]; then
    check_pass "CPU: ${CPU_CORES} cores available (load: ${CPU_LOAD})"
else
    check_warn "CPU: ${CPU_CORES} cores (may be tight for ${EXPECTED_USERS} users)"
fi

# Memory
MEM_AVAIL_KB=$(grep MemAvailable /proc/meminfo | awk '{print $2}')
MEM_AVAIL_GB=$((MEM_AVAIL_KB / 1024 / 1024))
MEM_NEEDED_GB=$EXPECTED_USERS  # ~1GB per user

if [[ "$MEM_AVAIL_GB" -ge "$MEM_NEEDED_GB" ]]; then
    check_pass "Memory: ${MEM_AVAIL_GB}GB available (need ~${MEM_NEEDED_GB}GB)"
else
    check_warn "Memory: ${MEM_AVAIL_GB}GB available (need ~${MEM_NEEDED_GB}GB)"
fi

# Disk
DISK_AVAIL=$(df -h / | tail -1 | awk '{print $4}')
DISK_PERCENT=$(df / | tail -1 | awk '{print $5}' | tr -d '%')

if [[ "$DISK_PERCENT" -lt 80 ]]; then
    check_pass "Disk: ${DISK_AVAIL} available (${DISK_PERCENT}% used)"
elif [[ "$DISK_PERCENT" -lt 90 ]]; then
    check_warn "Disk: ${DISK_AVAIL} available (${DISK_PERCENT}% used)"
else
    check_fail "Disk: ${DISK_AVAIL} available (${DISK_PERCENT}% used - critical!)"
fi

# Uptime
UPTIME=$(uptime -p)
check_pass "Uptime: ${UPTIME}"

# =============================================================================
# Section 4: Current Sessions
# =============================================================================
print_section "Current Sessions"

MAX_SESSIONS_CFG=$(grep -E '^MaxSessions' /etc/xrdp/sesman.ini 2>/dev/null | cut -d= -f2 | tr -d ' ')
MAX_SESSIONS_CFG=${MAX_SESSIONS_CFG:-50}

CURRENT_SESSIONS=$(who 2>/dev/null | wc -l)
AVAILABLE_SLOTS=$((MAX_SESSIONS_CFG - CURRENT_SESSIONS))

if [[ "$MAX_SESSIONS_CFG" -ge "$EXPECTED_USERS" ]]; then
    check_pass "MaxSessions: ${MAX_SESSIONS_CFG} (>= ${EXPECTED_USERS} expected)"
else
    check_fail "MaxSessions: ${MAX_SESSIONS_CFG} (< ${EXPECTED_USERS} expected)"
fi

if [[ "$AVAILABLE_SLOTS" -ge "$EXPECTED_USERS" ]]; then
    check_pass "Sessions: ${CURRENT_SESSIONS} active, ${AVAILABLE_SLOTS} slots available"
else
    check_warn "Sessions: ${CURRENT_SESSIONS} active, only ${AVAILABLE_SLOTS} slots available"
fi

# List current sessions
if [[ "$CURRENT_SESSIONS" -gt 0 ]]; then
    echo ""
    echo "  Active sessions:"
    who | while read line; do
        echo "    - $line"
    done
fi

# =============================================================================
# Section 5: Network Configuration
# =============================================================================
print_section "Network Configuration"

# Get primary interface
IFACE=$(ip -o link show | grep 'state UP' | grep -v lo | head -1 | awk -F': ' '{print $2}')
MTU=$(ip link show "$IFACE" 2>/dev/null | grep -oP 'mtu \K[0-9]+')

if [[ -n "$MTU" ]]; then
    if [[ "$MTU" -le 1280 ]]; then
        check_pass "MTU: ${MTU} on ${IFACE} (VPN-optimized)"
    elif [[ "$MTU" -le 1400 ]]; then
        check_warn "MTU: ${MTU} on ${IFACE} (may cause issues over VPN)"
    else
        check_warn "MTU: ${MTU} on ${IFACE} (recommend 1200-1280 for VPN)"
    fi
else
    check_warn "MTU: Could not determine"
fi

# MSS clamping
MSS_RULES=$(iptables -t mangle -L -n 2>/dev/null | grep -c TCPMSS || echo "0")
if [[ "$MSS_RULES" -gt 0 ]]; then
    check_pass "MSS clamping: ${MSS_RULES} rule(s) active"
else
    check_warn "MSS clamping: No rules (recommend for VPN)"
fi

# =============================================================================
# Section 6: Recent Errors
# =============================================================================
print_section "Recent Errors (last 100 log lines)"

CRITICAL_ERRORS=$(tail -100 /var/log/xrdp-sesman.log 2>/dev/null | grep -c 'CRITICAL\|FATAL' || echo "0")
ERROR_COUNT=$(tail -100 /var/log/xrdp-sesman.log 2>/dev/null | grep -c '\[ERROR\]' || echo "0")

if [[ "$CRITICAL_ERRORS" -gt 0 ]]; then
    check_fail "Critical errors in log: ${CRITICAL_ERRORS}"
else
    check_pass "No critical errors in recent logs"
fi

if [[ "$ERROR_COUNT" -gt 10 ]]; then
    check_warn "Regular errors in log: ${ERROR_COUNT} (some expected)"
else
    check_pass "Error count normal: ${ERROR_COUNT}"
fi

# =============================================================================
# Summary
# =============================================================================
print_section "Summary"
echo ""

TOTAL_CHECKS=$((PASS_COUNT + WARN_COUNT + FAIL_COUNT))

if [[ "$FAIL_COUNT" -eq 0 ]]; then
    if [[ "$WARN_COUNT" -eq 0 ]]; then
        echo -e "${GREEN}┌────────────────────────────────────────────────────────────┐${NC}"
        echo -e "${GREEN}│              SERVER HEALTH: EXCELLENT                      │${NC}"
        echo -e "${GREEN}├────────────────────────────────────────────────────────────┤${NC}"
        echo -e "${GREEN}│  All ${TOTAL_CHECKS} checks passed                                       │${NC}"
        echo -e "${GREEN}│  Server is READY for ${EXPECTED_USERS} users                              │${NC}"
        echo -e "${GREEN}└────────────────────────────────────────────────────────────┘${NC}"
        EXIT_CODE=0
    else
        echo -e "${YELLOW}┌────────────────────────────────────────────────────────────┐${NC}"
        echo -e "${YELLOW}│              SERVER HEALTH: GOOD                           │${NC}"
        echo -e "${YELLOW}├────────────────────────────────────────────────────────────┤${NC}"
        echo -e "${YELLOW}│  ${PASS_COUNT} passed, ${WARN_COUNT} warnings, ${FAIL_COUNT} failed                          │${NC}"
        echo -e "${YELLOW}│  Server is READY (with minor warnings)                     │${NC}"
        echo -e "${YELLOW}└────────────────────────────────────────────────────────────┘${NC}"
        EXIT_CODE=0
    fi
else
    echo -e "${RED}┌────────────────────────────────────────────────────────────┐${NC}"
    echo -e "${RED}│              SERVER HEALTH: ISSUES FOUND                   │${NC}"
    echo -e "${RED}├────────────────────────────────────────────────────────────┤${NC}"
    echo -e "${RED}│  ${PASS_COUNT} passed, ${WARN_COUNT} warnings, ${FAIL_COUNT} failed                          │${NC}"
    echo -e "${RED}│  Review failed checks before proceeding                    │${NC}"
    echo -e "${RED}└────────────────────────────────────────────────────────────┘${NC}"
    EXIT_CODE=1
fi

echo ""
echo "Checks: ${PASS_COUNT} passed, ${WARN_COUNT} warnings, ${FAIL_COUNT} failed"
echo ""

# Recommendations
if [[ "$FAIL_COUNT" -gt 0 || "$WARN_COUNT" -gt 0 ]]; then
    echo "Recommendations:"
    if [[ "$XRDP_STATUS" != "active" || "$SESMAN_STATUS" != "active" ]]; then
        echo "  - Start xRDP services: sudo systemctl start xrdp xrdp-sesman"
    fi
    if [[ -n "$WMEM" && "$WMEM" -lt 16777216 ]]; then
        echo "  - Optimize buffers: sudo ./xrdp-ultimate-optimizer.sh --apply-buffers --local"
    fi
    if [[ -n "$MTU" && "$MTU" -gt 1280 ]]; then
        echo "  - Optimize MTU: sudo ./xrdp-ultimate-optimizer.sh --apply-mtu --local"
    fi
    echo ""
fi

exit $EXIT_CODE
