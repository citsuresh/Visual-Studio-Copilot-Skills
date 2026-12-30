#!/usr/bin/env python3
r"""Local UI-map store and weighted route planner.

Purpose: persist observed application UI nodes and transitions, then plan the
lowest estimated-cost route through verified transitions.
Parameters: CLI subcommands; COPILOT_UI_MAP_DB overrides the default database.
Modifies: the SQLite database under %USERPROFILE%\.copilot\ui-maps by default.
"""

from __future__ import annotations

import argparse
import heapq
import json
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def canonical_json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def database_path() -> Path:
    override = os.environ.get("COPILOT_UI_MAP_DB")
    if override:
        return Path(override).expanduser().resolve()
    return Path.home() / ".copilot" / "ui-maps" / "ui-maps.db"


def connect(path: Path | None = None) -> sqlite3.Connection:
    db_path = path or database_path()
    db_path.parent.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(str(db_path), timeout=10)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA foreign_keys = ON")
    connection.execute("PRAGMA journal_mode = WAL")
    initialize(connection)
    return connection


def initialize(connection: sqlite3.Connection) -> None:
    connection.executescript(
        """
        CREATE TABLE IF NOT EXISTS apps (
            app_id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            executable TEXT NOT NULL DEFAULT '',
            version TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS nodes (
            app_id TEXT NOT NULL,
            node_id TEXT NOT NULL,
            label TEXT NOT NULL,
            signature_json TEXT NOT NULL,
            first_seen_at TEXT NOT NULL,
            last_seen_at TEXT NOT NULL,
            observations INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (app_id, node_id),
            FOREIGN KEY (app_id) REFERENCES apps(app_id) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS edges (
            edge_id INTEGER PRIMARY KEY AUTOINCREMENT,
            app_id TEXT NOT NULL,
            source_node TEXT NOT NULL,
            target_node TEXT NOT NULL,
            action_type TEXT NOT NULL,
            action_json TEXT NOT NULL,
            preconditions_json TEXT NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            successes INTEGER NOT NULL DEFAULT 0,
            failures INTEGER NOT NULL DEFAULT 0,
            elapsed_ms_total INTEGER NOT NULL DEFAULT 0,
            tool_calls_total INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            last_attempt_at TEXT,
            UNIQUE (app_id, source_node, target_node, action_type, action_json, preconditions_json),
            FOREIGN KEY (app_id, source_node) REFERENCES nodes(app_id, node_id) ON DELETE CASCADE,
            FOREIGN KEY (app_id, target_node) REFERENCES nodes(app_id, node_id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS ix_edges_from ON edges(app_id, source_node);
        """
    )
    connection.commit()


def parse_json_object(text: str, argument: str) -> dict[str, Any]:
    # "@path" reads the JSON from a file: Windows PowerShell 5.1 damages quotes in native arguments.
    if text.startswith("@"):
        try:
            text = Path(text[1:]).read_text(encoding="utf-8-sig")
        except (OSError, UnicodeError) as error:
            raise ValueError(f"{argument} file could not be read: {type(error).__name__}") from error
    try:
        value = json.loads(text)
    except json.JSONDecodeError as error:
        raise ValueError(f"{argument} must be valid JSON: {error.msg}") from error
    if not isinstance(value, dict):
        raise ValueError(f"{argument} must be a JSON object")
    return value


def add_app(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    now = utc_now()
    connection.execute(
        """INSERT INTO apps(app_id, name, executable, version, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(app_id) DO UPDATE SET name=excluded.name,
             executable=excluded.executable, version=excluded.version, updated_at=excluded.updated_at""",
        (args.app_id, args.name, args.executable, args.version, now, now),
    )
    connection.commit()
    return {"ok": True, "app_id": args.app_id}


def add_node(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    signature = parse_json_object(args.signature, "--signature")
    now = utc_now()
    cursor = connection.execute(
        """INSERT INTO nodes(app_id, node_id, label, signature_json, first_seen_at, last_seen_at)
           VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(app_id, node_id) DO UPDATE SET label=excluded.label,
             signature_json=excluded.signature_json, last_seen_at=excluded.last_seen_at,
             observations=nodes.observations + 1""",
        (args.app_id, args.node_id, args.label, canonical_json(signature), now, now),
    )
    connection.commit()
    return {"ok": True, "app_id": args.app_id, "node_id": args.node_id}


def add_edge(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    action = parse_json_object(args.action, "--action")
    preconditions = parse_json_object(args.when, "--when")
    now = utc_now()
    connection.execute(
        """INSERT OR IGNORE INTO edges(
             app_id, source_node, target_node, action_type, action_json,
             preconditions_json, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?)""",
        (args.app_id, args.source, args.target, args.action_type,
         canonical_json(action), canonical_json(preconditions), now),
    )
    row = connection.execute(
        """SELECT edge_id FROM edges WHERE app_id=? AND source_node=? AND target_node=?
           AND action_type=? AND action_json=? AND preconditions_json=?""",
        (args.app_id, args.source, args.target, args.action_type,
         canonical_json(action), canonical_json(preconditions)),
    ).fetchone()
    connection.commit()
    return {"ok": True, "edge_id": row["edge_id"], "created": connection.total_changes > 0}


def record_result(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    row = connection.execute("SELECT edge_id FROM edges WHERE edge_id=?", (args.edge_id,)).fetchone()
    if row is None:
        raise ValueError(f"unknown edge_id: {args.edge_id}")
    success = args.outcome == "success"
    connection.execute(
        """UPDATE edges SET attempts=attempts+1,
             successes=successes+?, failures=failures+?,
             elapsed_ms_total=elapsed_ms_total+?, tool_calls_total=tool_calls_total+?,
             last_attempt_at=? WHERE edge_id=?""",
        (int(success), int(not success), args.elapsed_ms, args.tool_calls,
         utc_now(), args.edge_id),
    )
    connection.commit()
    return {"ok": True, "edge_id": args.edge_id, "outcome": args.outcome}


def preconditions_match(required: dict[str, Any], context: dict[str, Any]) -> bool:
    return all(key in context and context[key] == value for key, value in required.items())


def plan_route(
    connection: sqlite3.Connection,
    app_id: str,
    source: str,
    target: str,
    context: dict[str, Any],
    failure_penalty_ms: int,
    include_unverified: bool = False,
) -> dict[str, Any]:
    nodes = connection.execute(
        "SELECT node_id, label FROM nodes WHERE app_id=? AND node_id IN (?, ?)",
        (app_id, source, target),
    ).fetchall()
    if len({row["node_id"] for row in nodes}) != 2:
        raise ValueError("source and target must both exist in the selected app map")
    if source == target:
        return {"ok": True, "route": [], "route_cost_ms": 0, "estimated_success": 1.0}

    edge_query = "SELECT * FROM edges WHERE app_id=? AND successes > 0"
    if include_unverified:
        edge_query = "SELECT * FROM edges WHERE app_id=? AND (successes > 0 OR attempts = 0)"
    rows = connection.execute(edge_query + " ORDER BY edge_id", (app_id,)).fetchall()
    adjacency: dict[str, list[tuple[str, float, sqlite3.Row, float]]] = {}
    for edge in rows:
        preconditions = json.loads(edge["preconditions_json"])
        if not preconditions_match(preconditions, context):
            continue
        attempts = edge["attempts"]
        verified = edge["successes"] > 0
        if verified:
            # Laplace smoothing avoids treating one observed success as certainty.
            success_probability = (edge["successes"] + 1) / (attempts + 2)
            average_ms = edge["elapsed_ms_total"] / attempts
        else:
            success_probability = 0.5
            average_ms = 0
        expected_cost = average_ms + (1 - success_probability) * failure_penalty_ms
        adjacency.setdefault(edge["source_node"], []).append(
            (edge["target_node"], expected_cost, edge, success_probability)
        )

    distances: dict[str, float] = {source: 0.0}
    previous: dict[str, tuple[str, sqlite3.Row, float]] = {}
    queue: list[tuple[float, str]] = [(0.0, source)]
    while queue:
        cost, current = heapq.heappop(queue)
        if cost != distances.get(current):
            continue
        if current == target:
            break
        for next_node, edge_cost, edge, success_probability in adjacency.get(current, []):
            candidate = cost + edge_cost
            if candidate < distances.get(next_node, float("inf")):
                distances[next_node] = candidate
                previous[next_node] = (current, edge, success_probability)
                heapq.heappush(queue, (candidate, next_node))

    if target not in distances:
        return {"ok": True, "route": None, "needs_exploration": True}

    route: list[dict[str, Any]] = []
    node_labels = {row["node_id"]: row["label"] for row in connection.execute(
        "SELECT node_id, label FROM nodes WHERE app_id=?", (app_id,)
    ).fetchall()}
    current = target
    probabilities: list[float] = []
    while current != source:
        prior, edge, success_probability = previous[current]
        probabilities.append(success_probability)
        route.append({
            "edge_id": edge["edge_id"],
            "from": prior,
            "from_label": node_labels.get(prior, prior),
            "to": current,
            "to_label": node_labels.get(current, current),
            "action_type": edge["action_type"],
            "action": json.loads(edge["action_json"]),
            "verified": edge["successes"] > 0,
            "success_probability": round(success_probability, 4),
            "attempts": edge["attempts"],
            "average_tool_calls": (
                round(edge["tool_calls_total"] / edge["attempts"], 2)
                if edge["attempts"] else None
            ),
        })
        current = prior
    route.reverse()
    probability = 1.0
    for item in probabilities:
        probability *= item
    return {
        "ok": True,
        "route": route,
        "route_cost_ms": round(distances[target], 1),
        "estimated_success": round(probability, 4),
    }


def export_app(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    app = connection.execute("SELECT * FROM apps WHERE app_id=?", (args.app_id,)).fetchone()
    if app is None:
        raise ValueError(f"unknown app_id: {args.app_id}")
    output = Path(args.output).expanduser().resolve()
    if output == database_path():
        raise ValueError("export output must not be the active database file")
    if output.exists() and not args.force:
        raise ValueError(f"output already exists; pass --force to replace it: {output}")

    nodes = connection.execute(
        "SELECT node_id, label, signature_json FROM nodes WHERE app_id=? ORDER BY node_id",
        (args.app_id,),
    ).fetchall()
    edges = connection.execute(
        """SELECT source_node, target_node, action_type, action_json, preconditions_json
           FROM edges WHERE app_id=? ORDER BY edge_id""",
        (args.app_id,),
    ).fetchall()
    portable_map = {
        "schema": 1,
        "app": {"app_id": app["app_id"], "name": app["name"],
                "executable": app["executable"], "version": app["version"]},
        "nodes": [{"node_id": row["node_id"], "label": row["label"],
                   "signature": json.loads(row["signature_json"])} for row in nodes],
        "edges": [{"source": row["source_node"], "target": row["target_node"],
                   "action_type": row["action_type"], "action": json.loads(row["action_json"]),
                   "when": json.loads(row["preconditions_json"])} for row in edges],
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(portable_map, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return {"ok": True, "output": str(output), "nodes": len(nodes), "edges": len(edges),
            "outcomes_exported": False}


def list_maps(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    if args.app_id is None:
        rows = connection.execute(
            """
            SELECT a.app_id, a.name, a.executable,
                   (SELECT COUNT(*) FROM nodes n WHERE n.app_id = a.app_id) AS nodes,
                   (SELECT COUNT(*) FROM edges e WHERE e.app_id = a.app_id) AS edges
            FROM apps a ORDER BY a.app_id
            """
        ).fetchall()
        return {"ok": True, "apps": [dict(row) for row in rows]}
    nodes = connection.execute(
        "SELECT node_id, label, signature_json FROM nodes WHERE app_id = ? ORDER BY node_id",
        (args.app_id,),
    ).fetchall()
    return {
        "ok": True,
        "app_id": args.app_id,
        "nodes": [
            {"node_id": row["node_id"], "label": row["label"],
             "signature": json.loads(row["signature_json"])}
            for row in nodes
        ],
    }


def read_portable_map(filename: str) -> tuple[dict[str, str], list[dict[str, Any]], list[dict[str, Any]]]:
    try:
        data = json.loads(Path(filename).expanduser().read_text(encoding="utf-8"))
    except OSError as error:
        raise ValueError(f"cannot read map file: {error}") from error
    except json.JSONDecodeError as error:
        raise ValueError(f"map file is not valid JSON: {error.msg}") from error
    if not isinstance(data, dict) or type(data.get("schema")) is not int or data["schema"] != 1:
        raise ValueError("unsupported or invalid UI-map export schema")
    app = data.get("app")
    if not isinstance(app, dict):
        raise ValueError("map file must contain an app object")
    for key in ("app_id", "name"):
        if not isinstance(app.get(key), str) or not app[key].strip():
            raise ValueError(f"map app {key} must be a non-empty string")
    app_record = {key: app.get(key, "") for key in ("app_id", "name", "executable", "version")}
    if any(not isinstance(value, str) for value in app_record.values()):
        raise ValueError("map app fields must be strings")

    raw_nodes = data.get("nodes")
    raw_edges = data.get("edges")
    if not isinstance(raw_nodes, list) or not isinstance(raw_edges, list):
        raise ValueError("map file must contain nodes and edges arrays")
    nodes: list[dict[str, Any]] = []
    node_ids: set[str] = set()
    for node in raw_nodes:
        if not isinstance(node, dict) or not all(
            isinstance(node.get(key), str) and node[key].strip() for key in ("node_id", "label")
        ) or not isinstance(node.get("signature"), dict):
            raise ValueError("each node needs non-empty node_id/label strings and a signature object")
        if node["node_id"] in node_ids:
            raise ValueError(f"duplicate node_id in map file: {node['node_id']}")
        node_ids.add(node["node_id"])
        nodes.append(node)
    edges: list[dict[str, Any]] = []
    for edge in raw_edges:
        if not isinstance(edge, dict) or not all(
            isinstance(edge.get(key), str) and edge[key].strip() for key in ("source", "target", "action_type")
        ) or not isinstance(edge.get("action"), dict) or not isinstance(edge.get("when", {}), dict):
            raise ValueError("each edge needs source/target/action_type strings and action/when objects")
        if edge["source"] not in node_ids or edge["target"] not in node_ids:
            raise ValueError("every imported edge must refer to nodes in the same map file")
        edges.append(edge)
    return app_record, nodes, edges


def import_map(connection: sqlite3.Connection, args: argparse.Namespace) -> dict[str, Any]:
    app, nodes, edges = read_portable_map(args.input)
    now = utc_now()
    connection.execute(
        """INSERT OR IGNORE INTO apps(app_id, name, executable, version, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?)""",
        (app["app_id"], app["name"], app["executable"], app["version"], now, now),
    )
    nodes_added = 0
    for node in nodes:
        before = connection.total_changes
        connection.execute(
            """INSERT OR IGNORE INTO nodes(
                 app_id, node_id, label, signature_json, first_seen_at, last_seen_at, observations)
               VALUES (?, ?, ?, ?, ?, ?, 0)""",
            (app["app_id"], node["node_id"], node["label"],
             canonical_json(node["signature"]), now, now),
        )
        nodes_added += connection.total_changes - before
    edges_added = 0
    for edge in edges:
        before = connection.total_changes
        connection.execute(
            """INSERT OR IGNORE INTO edges(
                 app_id, source_node, target_node, action_type, action_json,
                 preconditions_json, created_at)
               VALUES (?, ?, ?, ?, ?, ?, ?)""",
            (app["app_id"], edge["source"], edge["target"], edge["action_type"],
             canonical_json(edge["action"]), canonical_json(edge.get("when", {})), now),
        )
        edges_added += connection.total_changes - before
    connection.commit()
    return {"ok": True, "app_id": app["app_id"], "nodes_added": nodes_added,
            "edges_added": edges_added, "outcomes_imported": False}


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Store and plan routes through a personal UI map")
    commands = parser.add_subparsers(dest="command", required=True)

    app = commands.add_parser("app", help="register or update an app identity")
    app.add_argument("--app-id", required=True)
    app.add_argument("--name", required=True)
    app.add_argument("--executable", default="")
    app.add_argument("--version", default="")
    app.set_defaults(handler=add_app)

    node = commands.add_parser("node", help="record an observed screen node")
    node.add_argument("--app-id", required=True)
    node.add_argument("--node-id", required=True)
    node.add_argument("--label", required=True)
    node.add_argument("--signature", required=True, help="JSON object of stable screen anchors")
    node.set_defaults(handler=add_node)

    edge = commands.add_parser("edge", help="record a UI transition")
    edge.add_argument("--app-id", required=True)
    edge.add_argument("--source", required=True)
    edge.add_argument("--target", required=True)
    edge.add_argument("--action-type", required=True, help="for example uia, shortcut, or menu")
    edge.add_argument("--action", required=True, help="JSON object describing the action")
    edge.add_argument("--when", default="{}", help="JSON object of required context values")
    edge.set_defaults(handler=add_edge)

    result = commands.add_parser("result", help="record an observed transition outcome")
    result.add_argument("--edge-id", type=int, required=True)
    result.add_argument("--outcome", choices=("success", "failure"), required=True)
    result.add_argument("--elapsed-ms", type=int, default=0)
    result.add_argument("--tool-calls", type=int, default=1)
    result.set_defaults(handler=record_result)

    plan = commands.add_parser("plan", help="find the lowest estimated-cost known route")
    plan.add_argument("--app-id", required=True)
    plan.add_argument("--from", dest="source", required=True)
    plan.add_argument("--to", dest="target", required=True)
    plan.add_argument("--context", default="{}", help="JSON object describing the live context")
    plan.add_argument("--failure-penalty-ms", type=int, default=10000)
    plan.add_argument("--include-unverified", action="store_true",
                      help="include untried edges as candidates; they must be verified before reuse")
    plan.set_defaults(handler=None)

    listing = commands.add_parser("list", help="list known apps, or one app's screens and selectors")
    listing.add_argument("--app-id")
    listing.set_defaults(handler=list_maps)

    export = commands.add_parser("export", help="write a portable app map without outcome history")
    export.add_argument("--app-id", required=True)
    export.add_argument("--output", required=True)
    export.add_argument("--force", action="store_true", help="replace an existing output file")
    export.set_defaults(handler=export_app)

    import_command = commands.add_parser("import", help="merge a portable map as unverified candidates")
    import_command.add_argument("--input", required=True)
    import_command.set_defaults(handler=import_map)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if getattr(args, "elapsed_ms", 0) < 0 or getattr(args, "tool_calls", 0) < 0:
        parser.error("elapsed time and tool-call count must not be negative")
    if getattr(args, "failure_penalty_ms", 0) < 0:
        parser.error("failure penalty must not be negative")
    try:
        with connect() as connection:
            if args.command == "plan":
                context = parse_json_object(args.context, "--context")
                result = plan_route(connection, args.app_id, args.source, args.target,
                                    context, args.failure_penalty_ms, args.include_unverified)
            else:
                result = args.handler(connection, args)
    except (OSError, ValueError, sqlite3.Error) as error:
        print(json.dumps({"ok": False, "error": str(error)}, ensure_ascii=False,
                         separators=(",", ":")), file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
