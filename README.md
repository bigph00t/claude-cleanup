# claude-cleanup

A passive daemon that automatically cleans up orphaned Claude Code processes.

## Problem

Claude Code spawns various child processes (MCP servers for playwright, filesystem, plugins) that don't always get cleaned up when sessions end. Over time, these orphaned processes accumulate and consume significant memory.

Common orphan types:
- `mcp-server-playwright` - Browser automation MCP server
- `mcp-server-filesystem` - File system MCP server
- `mcp-server.cjs` - Plugin MCP servers (e.g., claude-mem)
- Background Claude sessions that lost their parent terminal

## Solution

This daemon runs passively in the background and periodically:

1. **Detects orphaned MCP servers** - Processes whose parent Claude session no longer exists
2. **Finds old background sessions** - Claude processes running longer than a threshold (default: 4 hours) without a controlling terminal
3. **Cleans init orphans** - Processes with `ppid=1` (adopted by init after parent died)

## Installation

```bash
git clone https://github.com/bigph00t/claude-cleanup.git
cd claude-cleanup
chmod +x install.sh
./install.sh
```

Then enable the service:

```bash
systemctl --user enable --now claude-cleanup
```

## Usage

### Systemd Service (Recommended)

```bash
# Enable and start
systemctl --user enable --now claude-cleanup

# Check status
systemctl --user status claude-cleanup

# View logs
journalctl --user -u claude-cleanup -f

# Stop
systemctl --user stop claude-cleanup
```

### Manual Execution

```bash
# Run once (for testing)
claude-cleanup.sh --once --verbose

# Dry run (see what would be killed without actually killing)
claude-cleanup.sh --once --dry-run --verbose

# Run as daemon
claude-cleanup.sh --verbose
```

## Configuration

Edit `~/.config/systemd/user/claude-cleanup.service` to change settings:

| Environment Variable | Default | Description |
|---------------------|---------|-------------|
| `CLAUDE_CLEANUP_MAX_AGE_HOURS` | 4 | Kill background sessions older than this |
| `CLAUDE_CLEANUP_INTERVAL` | 300 | Check interval in seconds (5 minutes) |
| `CLAUDE_CLEANUP_VERBOSE` | false | Enable verbose logging |
| `CLAUDE_CLEANUP_DRY_RUN` | false | Don't actually kill, just log |
| `CLAUDE_CLEANUP_LOG` | `~/.claude-cleanup.log` | Log file location |

After editing, reload:

```bash
systemctl --user daemon-reload
systemctl --user restart claude-cleanup
```

## Safety

The daemon is designed to be conservative:

- **Never kills interactive sessions** - Only targets processes without a TTY
- **Respects active subagents** - Won't kill `--output-format stream-json` processes with living parents
- **Graceful shutdown** - Uses SIGTERM first, SIGKILL only after 5s timeout
- **Dry-run mode** - Test before enabling

## Logs

Default log location: `~/.claude-cleanup.log`

View with:
```bash
tail -f ~/.claude-cleanup.log
```

Or via journalctl:
```bash
journalctl --user -u claude-cleanup -f
```

## Uninstall

```bash
./uninstall.sh
```

## License

MIT

## Related

- [claude-mem](https://github.com/thedotmack/claude-mem) - Memory plugin for Claude Code
- [Claude Code](https://claude.ai/claude-code) - Anthropic's CLI for Claude
