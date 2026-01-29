#!/bin/bash
#
# cleanup-session.sh - Clean corrupted xRDP/XFCE session for a user
#
# Fixes login failures caused by xfce4-session segfaults (exit code 139)
# by cleaning stale ICE sockets, X11 locks, and corrupted session cache.
#
# Usage: cleanup-session.sh <username>
# Example: cleanup-session.sh pod01
#
# Must be run as root or with sudo.
#

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_success() { echo -e "${GREEN}[OK]${NC} $1"; }
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[WARN]${NC} $1"; }
print_info() { echo -e "[INFO] $1"; }

# Check if running as root
if [[ $EUID -ne 0 ]]; then
    print_error "This script must be run as root"
    echo "Usage: sudo $0 <username>"
    exit 1
fi

# Check arguments
USER="${1}"

if [[ -z "$USER" ]]; then
    echo "Usage: $0 <username>"
    echo "Example: $0 pod01"
    echo ""
    echo "This script cleans corrupted xRDP/XFCE session files for a user,"
    echo "fixing login failures caused by xfce4-session segfaults."
    exit 1
fi

# Verify user exists
if ! id "$USER" &>/dev/null; then
    print_error "User '$USER' does not exist"
    exit 1
fi

HOME_DIR=$(eval echo "~$USER")

echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  xRDP Session Cleanup for: $USER"
echo "═══════════════════════════════════════════════════════════"
echo ""

# Step 1: Kill user processes
print_info "Step 1/5: Killing user processes..."
if pkill -u "$USER" 2>/dev/null; then
    print_success "Killed running processes"
else
    print_info "No processes running for $USER"
fi
sleep 1

# Step 2: Clean stale ICE sockets
print_info "Step 2/5: Cleaning ICE sockets..."
ICE_COUNT=$(find /tmp/.ICE-unix -user "$USER" 2>/dev/null | wc -l)
if [[ $ICE_COUNT -gt 0 ]]; then
    find /tmp/.ICE-unix -user "$USER" -delete 2>/dev/null
    print_success "Removed $ICE_COUNT ICE socket(s)"
else
    print_info "No ICE sockets found"
fi

# Step 3: Remove stale X11 lock files owned by user
print_info "Step 3/5: Cleaning X11 lock files..."
LOCK_COUNT=0
for lock in /tmp/.X*-lock; do
    if [[ -f "$lock" ]]; then
        owner=$(stat -c '%U' "$lock" 2>/dev/null)
        if [[ "$owner" = "$USER" ]]; then
            rm -f "$lock"
            echo "  Removed: $lock"
            ((LOCK_COUNT++))
        fi
    fi
done
if [[ $LOCK_COUNT -gt 0 ]]; then
    print_success "Removed $LOCK_COUNT lock file(s)"
else
    print_info "No X11 lock files found"
fi

# Step 4: Clear XFCE session cache
print_info "Step 4/5: Clearing session cache..."
CACHE_CLEANED=0

if [[ -d "${HOME_DIR}/.cache/sessions" ]]; then
    rm -rf "${HOME_DIR}/.cache/sessions/"* 2>/dev/null
    print_success "Cleared ~/.cache/sessions/"
    ((CACHE_CLEANED++))
fi

# Also clean xfce4-session specific cache
for cache in "${HOME_DIR}/.cache/xfce4-session-"*; do
    if [[ -e "$cache" ]]; then
        rm -rf "$cache" 2>/dev/null
        print_success "Cleared $cache"
        ((CACHE_CLEANED++))
    fi
done

if [[ $CACHE_CLEANED -eq 0 ]]; then
    print_info "No session cache to clear"
fi

# Step 5: Clear Xauthority (will be regenerated)
print_info "Step 5/5: Clearing Xauthority files..."
AUTH_CLEANED=0

if [[ -f "${HOME_DIR}/.Xauthority" ]]; then
    rm -f "${HOME_DIR}/.Xauthority"
    print_success "Removed ~/.Xauthority"
    ((AUTH_CLEANED++))
fi

if [[ -f "${HOME_DIR}/.ICEauthority" ]]; then
    rm -f "${HOME_DIR}/.ICEauthority"
    print_success "Removed ~/.ICEauthority"
    ((AUTH_CLEANED++))
fi

if [[ $AUTH_CLEANED -eq 0 ]]; then
    print_info "No authority files to clear"
fi

# Summary
echo ""
echo "═══════════════════════════════════════════════════════════"
echo -e "${GREEN}  Cleanup complete for $USER${NC}"
echo "═══════════════════════════════════════════════════════════"
echo ""
echo "The user can now log in via xRDP."
echo ""

# Optional: Show if any display is still locked
remaining_locks=$(ls /tmp/.X*-lock 2>/dev/null | wc -l)
if [[ $remaining_locks -gt 0 ]]; then
    print_warning "Note: $remaining_locks X11 lock file(s) exist for other users"
fi
