#!/bin/bash
#
# rollback.sh - Restore xRDP configuration to pre-optimization state
#
# This script reverts all changes made by xrdp-ultimate-optimizer.sh.
# Backups are stored in /var/backups/xrdp-optimizer/
#
# Usage: rollback.sh [backup_timestamp]
# Example: rollback.sh 20240129_143022
#
# If no timestamp provided, uses the most recent backup.
#
# Must be run as root or with sudo.
#

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_success() { echo -e "${GREEN}[OK]${NC} $1"; }
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[WARN]${NC} $1"; }
print_info() { echo -e "${BLUE}[INFO]${NC} $1"; }

# Check if running as root
if [[ $EUID -ne 0 ]]; then
    print_error "This script must be run as root"
    echo "Usage: sudo $0 [backup_timestamp]"
    exit 1
fi

BACKUP_DIR="/var/backups/xrdp-optimizer"
TIMESTAMP="${1}"

echo ""
echo "══════════════════════════════════════════════════════════════"
echo "              xRDP Optimization Rollback"
echo "══════════════════════════════════════════════════════════════"
echo ""

# Find backup to use
if [[ -n "$TIMESTAMP" ]]; then
    BACKUP_PATH="${BACKUP_DIR}/${TIMESTAMP}"
    if [[ ! -d "$BACKUP_PATH" ]]; then
        print_error "Backup not found: $BACKUP_PATH"
        echo ""
        echo "Available backups:"
        ls -1 "$BACKUP_DIR" 2>/dev/null || echo "  (none found)"
        exit 1
    fi
else
    # Use most recent backup
    BACKUP_PATH=$(ls -dt "${BACKUP_DIR}"/*/ 2>/dev/null | head -1)
    if [[ -z "$BACKUP_PATH" ]]; then
        print_error "No backups found in $BACKUP_DIR"
        exit 1
    fi
    TIMESTAMP=$(basename "$BACKUP_PATH")
fi

print_info "Using backup: $BACKUP_PATH"
echo ""

# Confirm
echo "This will restore the following:"
echo "  - /etc/xrdp/xrdp.ini"
echo "  - /etc/xrdp/sesman.ini"
echo "  - Remove optimization sysctl configs"
echo "  - Reset kernel parameters to defaults"
echo "  - Restore MTU to 1500"
echo "  - Remove iptables MSS clamping rules"
echo ""
read -p "Continue? [y/N] " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Rollback cancelled."
    exit 0
fi

echo ""

# Step 1: Restore xrdp.ini
print_info "Step 1/7: Restoring xrdp.ini..."
if [[ -f "${BACKUP_PATH}/xrdp.ini" ]]; then
    cp "${BACKUP_PATH}/xrdp.ini" /etc/xrdp/xrdp.ini
    print_success "Restored /etc/xrdp/xrdp.ini"
else
    print_warning "No xrdp.ini backup found, skipping"
fi

# Step 2: Restore sesman.ini
print_info "Step 2/7: Restoring sesman.ini..."
if [[ -f "${BACKUP_PATH}/sesman.ini" ]]; then
    cp "${BACKUP_PATH}/sesman.ini" /etc/xrdp/sesman.ini
    print_success "Restored /etc/xrdp/sesman.ini"
else
    print_warning "No sesman.ini backup found, restoring defaults"
    # Restore defaults
    if grep -q '^KillDisconnected' /etc/xrdp/sesman.ini; then
        sed -i 's/^KillDisconnected=.*/KillDisconnected=true/' /etc/xrdp/sesman.ini
    fi
    if grep -q '^DisconnectedTimeLimit' /etc/xrdp/sesman.ini; then
        sed -i 's/^DisconnectedTimeLimit=.*/DisconnectedTimeLimit=360/' /etc/xrdp/sesman.ini
    fi
fi

# Step 3: Remove optimization sysctl configs
print_info "Step 3/7: Removing optimization sysctl configs..."
rm -f /etc/sysctl.d/99-xrdp-buffers.conf 2>/dev/null && print_success "Removed 99-xrdp-buffers.conf" || true
rm -f /etc/sysctl.d/99-xrdp-vpn.conf 2>/dev/null && print_success "Removed 99-xrdp-vpn.conf" || true
rm -f /etc/sysctl.d/99-xrdp-optimized.conf 2>/dev/null && print_success "Removed 99-xrdp-optimized.conf" || true

# Step 4: Restore default kernel parameters
print_info "Step 4/7: Restoring default kernel parameters..."

# Buffer sizes (Ubuntu 22.04 defaults)
sysctl -w net.core.wmem_max=212992 2>/dev/null || true
sysctl -w net.core.rmem_max=212992 2>/dev/null || true
print_success "Restored buffer sizes to 212992"

# MTU probing
sysctl -w net.ipv4.tcp_mtu_probing=0 2>/dev/null || true
print_success "Disabled tcp_mtu_probing"

# Slow start
sysctl -w net.ipv4.tcp_slow_start_after_idle=1 2>/dev/null || true
print_success "Enabled tcp_slow_start_after_idle"

# Keepalive (system defaults)
sysctl -w net.ipv4.tcp_keepalive_time=7200 2>/dev/null || true
sysctl -w net.ipv4.tcp_keepalive_intvl=75 2>/dev/null || true
sysctl -w net.ipv4.tcp_keepalive_probes=9 2>/dev/null || true
print_success "Restored TCP keepalive to defaults (7200/75/9)"

# Step 5: Restore MTU to 1500
print_info "Step 5/7: Restoring MTU to 1500..."
IFACE=$(ip -o link show | grep 'state UP' | grep -v lo | head -1 | awk -F': ' '{print $2}')
if [[ -n "$IFACE" ]]; then
    ip link set "$IFACE" mtu 1500
    print_success "Restored MTU to 1500 on $IFACE"

    # Try to update NetworkManager if available
    if which nmcli &>/dev/null; then
        CONN_NAME=$(nmcli -t -f NAME,DEVICE connection show --active | grep "$IFACE" | cut -d: -f1)
        if [[ -n "$CONN_NAME" ]]; then
            nmcli connection modify "$CONN_NAME" 802-3-ethernet.mtu 1500 2>/dev/null || true
            print_success "Updated NetworkManager connection"
        fi
    fi
else
    print_warning "Could not determine active interface"
fi

# Step 6: Remove iptables MSS clamping rules
print_info "Step 6/7: Removing iptables MSS clamping rules..."
iptables -t mangle -D POSTROUTING -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null && print_success "Removed POSTROUTING MSS rule" || print_info "No POSTROUTING MSS rule found"
iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null && print_success "Removed FORWARD MSS rule" || print_info "No FORWARD MSS rule found"

# Save cleaned iptables
if [[ -d /etc/iptables ]]; then
    iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
fi

# Step 7: Restart services
print_info "Step 7/7: Restarting xRDP services..."
systemctl restart xrdp-sesman 2>/dev/null || true
systemctl restart xrdp 2>/dev/null || true

# Verify services
sleep 2
XRDP_STATUS=$(systemctl is-active xrdp 2>/dev/null || echo "inactive")
SESMAN_STATUS=$(systemctl is-active xrdp-sesman 2>/dev/null || echo "inactive")

if [[ "$XRDP_STATUS" == "active" && "$SESMAN_STATUS" == "active" ]]; then
    print_success "xRDP services restarted successfully"
else
    print_warning "Service status - xrdp: $XRDP_STATUS, xrdp-sesman: $SESMAN_STATUS"
fi

# Summary
echo ""
echo "══════════════════════════════════════════════════════════════"
echo -e "${GREEN}              Rollback Complete${NC}"
echo "══════════════════════════════════════════════════════════════"
echo ""
echo "Current configuration:"
echo "  wmem_max: $(sysctl -n net.core.wmem_max)"
echo "  rmem_max: $(sysctl -n net.core.rmem_max)"
echo "  tcp_keepalive_time: $(sysctl -n net.ipv4.tcp_keepalive_time)s"
echo "  tcp_mtu_probing: $(sysctl -n net.ipv4.tcp_mtu_probing)"
if [[ -n "$IFACE" ]]; then
    echo "  MTU on $IFACE: $(ip link show "$IFACE" | grep -oP 'mtu \K[0-9]+')"
fi
echo ""
print_info "Note: A reboot may be required for all changes to fully take effect"
echo ""

# Remove rollback script from /usr/local/bin if it exists
if [[ -f /usr/local/bin/xrdp-optimizer-rollback.sh ]]; then
    rm -f /usr/local/bin/xrdp-optimizer-rollback.sh
    print_info "Removed auto-generated rollback script"
fi
