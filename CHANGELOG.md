# Changelog

All notable changes to the xRDP Optimization Toolkit will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.0.0] - 2024-01-29

### Added
- Comprehensive master script `xrdp-ultimate-optimizer.sh` consolidating all optimizations
- Interactive analysis mode with detailed configuration assessment
- Dry-run mode for previewing changes without applying them
- Automatic backup and rollback capability
- Session cleanup utility for XFCE 4.16 segfault issues
- Support for both local and remote (SSH) execution
- Detailed logging to `/var/log/xrdp-optimizer-*.log`
- Professional documentation for GitHub publication
- Example configuration files for xrdp.ini, sesman.ini, and sysctl.conf
- VPN-specific guidance for Cisco AnyConnect, OpenVPN, WireGuard, and GlobalProtect
- Comprehensive troubleshooting guide
- Performance benchmarks documentation

### Changed
- Increased default buffer sizes from 4MB to 16MB for better headroom
- Improved keepalive detection time from 2+ hours to ~2 minutes
- Better MTU handling with MSS clamping support

### Fixed
- Buffer exhaustion errors under high concurrent user load
- Session drops during VPN reconnections
- Lag after idle periods (TCP slow start)
- XFCE session corruption causing login failures

## [1.0.0] - 2024-11-11

### Added
- Initial xrdp_optimizer.sh script
- Initial xrdp_analyzer.sh diagnostic script
- xrdp_vpn_hotfix.sh for VPN-specific settings
- Basic documentation

### Known Issues
- Scripts required separate execution
- No unified rollback capability
- Limited error handling

## Types of Changes

- `Added` for new features
- `Changed` for changes in existing functionality
- `Deprecated` for soon-to-be removed features
- `Removed` for now removed features
- `Fixed` for any bug fixes
- `Security` for vulnerability fixes
