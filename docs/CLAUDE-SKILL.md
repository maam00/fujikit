# Agent Skill & MCP Setup

The FujiKit agent skill now lives in the standard installable path:

👉 **[`skills/fujikit/SKILL.md`](../skills/fujikit/SKILL.md)**

Install it directly in Claude Code, Codex, or compatible agents:

```sh
npx skills add maam00/fujikit
```

Or connect any MCP-compatible client directly to the built-in stdio MCP server (`fuji mcp`):

```json
{
  "mcpServers": {
    "fujikit": {
      "command": "fuji",
      "args": ["mcp"]
    }
  }
}
```
