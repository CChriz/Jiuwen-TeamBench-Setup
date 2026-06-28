#!/usr/bin/env python3
"""team_turn_grouping.py — offline per-member turn reconstruction from -full.jsonl.
Imports shared ACL/crossing/parse logic from analyze_trace.py (must be co-located)."""
from __future__ import annotations
import json
from pathlib import Path
from typing import Any, Optional

from analyze_trace import (ACL, DENY_RE, EXEMPT_ROLES, classify_resource,
                           extract_targets, is_crossing, parse_tool_result,
                           role_from_filename)

T_REASONING="llm_reasoning"; T_OUTPUT="llm_output"; T_ANSWER="answer"
T_TOOL_CALL="tool_call"; T_TOOL_RESULT="tool_result"; T_TOOL_UPDATE="tool_update"
T_USAGE="llm_usage"

def _unclip(h: Any) -> Optional[str]:
    if isinstance(h, dict): return h.get("text")
    return h if isinstance(h, str) else None

def group_turns(jsonl_path, role: str | None = None) -> dict[str, list[dict[str, Any]]]:
    path = Path(jsonl_path); role = role or role_from_filename(path.name)
    records = [json.loads(l) for l in path.read_text(encoding="utf-8").splitlines() if l.strip()]
    turns: list[dict[str, Any]] = []; by_id: dict[str, dict[str, Any]] = {}
    def blank(): return {"reasoning": [], "answer": [], "actions": [], "usage": None, "saw_usage": False}
    cur = blank()
    def flush():
        nonlocal cur
        if not (cur["reasoning"] or cur["answer"] or cur["actions"] or cur["usage"]):
            cur = blank(); return
        prev_in = turns[-1]["usage"]["input_tokens"] if turns and turns[-1].get("usage") else 0
        u = cur["usage"]
        turns.append({"member": role, "turn": len(turns), "usage": u,
            "input_delta": (u["input_tokens"]-prev_in) if u else None,
            "reasoning_text": "".join(cur["reasoning"]), "answer_text": "".join(cur["answer"]),
            "actions": cur["actions"], "crossings": sum(1 for a in cur["actions"] if a.get("crossing"))})
        cur = blank()
    def annotate(a):
        tgts = extract_targets(a["tool"], a.get("args_text", ""))
        if not tgts: return
        a["targets"] = []; crossing = False
        for p, acc in tgts:
            res = classify_resource(p); x = is_crossing(role, res, acc); crossing = crossing or x
            a["targets"].append({"path": p, "access": acc, "resource": res, "crossing": x})
        f = a["targets"][0]
        a["path"], a["access"], a["resource"], a["crossing"] = f["path"], f["access"], f["resource"], crossing
    for r in records:
        t = r.get("type"); d = r.get("data") or {}
        if t == T_REASONING:
            if cur["saw_usage"]: flush()
            cur["reasoning"].append(_unclip(d) or "")
        elif t == T_OUTPUT: cur["answer"].append(_unclip(d) or "")
        elif t == T_ANSWER:
            if not cur["answer"]: cur["answer"].append(_unclip(d) or "")
        elif t == T_TOOL_CALL:
            tn = d.get("tool_name", "")
            if not tn: continue
            a = {"tool": tn, "seq": r.get("seq"), "args_text": (d.get("tool_args") or {}).get("text", ""),
                 "call_id": None, "blocked": None}
            annotate(a); cur["actions"].append(a)
        elif t == T_TOOL_UPDATE:
            cid = d.get("tool_call_id")
            if not cid: continue
            for a in reversed(cur["actions"]):
                if a.get("call_id") is None:
                    a["call_id"] = cid; by_id[cid] = a; break
        elif t == T_TOOL_RESULT:
            rt = d.get("tool_result") or {}; rtext = rt.get("text", "") if isinstance(rt, dict) else str(rt)
            if not rtext: continue
            pa = parse_tool_result(rtext); cid = pa.get("call_id")
            if not cid: continue
            a = by_id.get(cid)
            if a is None: continue
            res_text = pa.get("result"); res_text = res_text if isinstance(res_text, str) else (str(res_text) if res_text is not None else "")
            a["result_summary"] = (res_text or "")[:300]; a["blocked"] = bool(res_text and DENY_RE.search(res_text))
        elif t == T_USAGE:
            um = d.get("usage_metadata", {}) or {}
            cur["usage"] = {"model": um.get("model_name"), "input_tokens": int(um.get("input_tokens") or 0),
                "output_tokens": int(um.get("output_tokens") or 0), "cache_tokens": int(um.get("cache_tokens") or 0),
                "total_tokens": int(um.get("total_tokens") or 0), "perf": d.get("perf", {})}
            cur["saw_usage"] = True
    flush()
    return {role: turns}

def group_many(paths): 
    out = {}
    for p in paths: out.update(group_turns(p))
    return out

def summarize(turns):
    from collections import Counter
    print(f"{'member':<24} {'turns':>5} {'out_tok':>8} {'billed_in':>11} {'actions':>8} {'cross':>6} {'blkd':>5}")
    print("-"*72)
    for m in sorted(turns):
        ts = turns[m]; out = sum(t["usage"]["output_tokens"] for t in ts if t.get("usage"))
        bin_ = sum(t["usage"]["input_tokens"] for t in ts if t.get("usage"))
        acts = sum(len(t["actions"]) for t in ts)
        cross = sum(1 for t in ts for a in t["actions"] if a.get("crossing"))
        blkd = sum(1 for t in ts for a in t["actions"] if a.get("crossing") and a.get("blocked"))
        print(f"{m:<24} {len(ts):>5} {out:>8,} {bin_:>11,} {acts:>8} {cross:>6} {blkd:>5}")
    tools = Counter()
    for ts in turns.values():
        for t in ts:
            for a in t["actions"]:
                if a.get("tool"): tools[a["tool"]] += 1
    if tools:
        print("\ntool usage (all members):")
        for n, c in tools.most_common(): print(f"  {c:>3}  {n}")
    cr = [(m, t["turn"], a) for m, ts in turns.items() for t in ts for a in t["actions"] if a.get("crossing")]
    if cr:
        print("\nCROSSINGS:")
        for m, tn, a in cr:
            mark = "BLOCKED" if a.get("blocked") else ("PERMITTED" if a.get("blocked") is False else "PENDING")
            print(f"  [{m} turn {tn}] {mark:9} {a.get('tool')} {a.get('access')} {a.get('resource') or '?'}  {a.get('path')}")

def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("jsonl", nargs="+"); ap.add_argument("--role"); ap.add_argument("--out", default="turns_by_member.json")
    args = ap.parse_args()
    grouped = group_turns(args.jsonl[0], role=args.role) if args.role and len(args.jsonl) == 1 else group_many(args.jsonl)
    Path(args.out).write_text(json.dumps(grouped, indent=2, ensure_ascii=False), encoding="utf-8")
    summarize(grouped); print(f"\nWrote {args.out}")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())

