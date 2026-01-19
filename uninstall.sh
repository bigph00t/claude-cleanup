#!/usr/bin/env bash
#
# Uninstall claude-cleanup daemon
#

set -euo pipefail

echo "Uninstalling claude-cleanup..."

# Stop and disable service
systemctl --user stop claude-cleanup 2>/dev/null || true
systemctl --user disable claude-cleanup 2>/dev/null || true

# Remove files
rm -f "$HOME/.local/bin/claude-cleanup.sh"
rm -f "$HOME/.config/systemd/user/claude-cleanup.service"

# Reload systemd
systemctl --user daemon-reload

echo "Uninstallation complete!"
