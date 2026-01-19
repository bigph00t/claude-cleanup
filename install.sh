#!/usr/bin/env bash
#
# Install claude-cleanup daemon
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="$HOME/.local/bin"
SERVICE_DIR="$HOME/.config/systemd/user"

echo "Installing claude-cleanup..."

# Create directories
mkdir -p "$INSTALL_DIR"
mkdir -p "$SERVICE_DIR"

# Install script
cp "$SCRIPT_DIR/claude-cleanup.sh" "$INSTALL_DIR/claude-cleanup.sh"
chmod +x "$INSTALL_DIR/claude-cleanup.sh"
echo "  Installed script to $INSTALL_DIR/claude-cleanup.sh"

# Install systemd service
cp "$SCRIPT_DIR/claude-cleanup.service" "$SERVICE_DIR/claude-cleanup.service"
echo "  Installed service to $SERVICE_DIR/claude-cleanup.service"

# Reload systemd
systemctl --user daemon-reload

echo ""
echo "Installation complete!"
echo ""
echo "Commands:"
echo "  Enable and start:  systemctl --user enable --now claude-cleanup"
echo "  Check status:      systemctl --user status claude-cleanup"
echo "  View logs:         journalctl --user -u claude-cleanup -f"
echo "  Run once (test):   claude-cleanup.sh --once --verbose"
echo "  Dry run:           claude-cleanup.sh --once --dry-run --verbose"
echo ""
echo "Configuration (edit ~/.config/systemd/user/claude-cleanup.service):"
echo "  CLAUDE_CLEANUP_MAX_AGE_HOURS  - Kill sessions older than this (default: 4)"
echo "  CLAUDE_CLEANUP_INTERVAL       - Check interval in seconds (default: 300)"
