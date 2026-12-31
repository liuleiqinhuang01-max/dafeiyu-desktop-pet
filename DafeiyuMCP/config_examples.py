"""Write examples beside the local server. Never edit any Host's actual configuration."""
import json
from pathlib import Path


def build_examples():
    folder = Path(__file__).resolve().parent / "构建"
    server = folder / "dafeiyu-mcp"
    if not server.is_file():
        raise SystemExit("请先执行 bash DafeiyuMCP/build.sh")
    spec = {"command": str(server), "args": []}
    host = {"mcpServers": {"dafeiyu": spec}}
    (folder / "mcp.json").write_text(
        json.dumps(host, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    codex = "[mcp_servers.dafeiyu]\n" + "".join(
        f"{k} = {json.dumps(v, ensure_ascii=False)}\n" for k, v in spec.items())
    (folder / "codex.toml").write_text(codex, encoding="utf-8")


if __name__ == "__main__":
    build_examples()
