#!/usr/bin/env python3
"""Convert League-Soccer's SQLite roster database into OpenPitchbox JSON.

Usage:
  python3 tools/import_league_soccer.py \
    /path/to/League-Soccer/data/databases/default/database.sqlite \
    assets/data/league_soccer_classic.json

The output keeps the source player profiles and metadata, plus a compact
1..20 attribute mapping for OpenPitchbox. The original database is not bundled.
"""

from __future__ import annotations

import json
import math
import re
import sqlite3
import sys
from pathlib import Path
from typing import Any

SOURCE_REPOSITORY = "https://github.com/haahaaahhaah-crypto/League-Soccer"
SOURCE_COMMIT = "087414cde936c3e26ed0b8c244d9d85425ec5657"

STAT_WEIGHTS: dict[str, tuple[tuple[str, float], ...]] = {
    "spd": (
        ("physical_velocity", 0.40),
        ("physical_acceleration", 0.35),
        ("physical_agility", 0.25),
    ),
    "sht": (
        ("technical_shot", 0.45),
        ("physical_shotpower", 0.25),
        ("technical_volley", 0.15),
        ("technical_header", 0.15),
    ),
    "pas": (
        ("technical_shortpass", 0.35),
        ("technical_highpass", 0.20),
        ("technical_ballcontrol", 0.20),
        ("technical_dribble", 0.10),
        ("mental_vision", 0.15),
    ),
    "tkl": (
        ("technical_standingtackle", 0.35),
        ("technical_slidingtackle", 0.25),
        ("mental_defensivepositioning", 0.25),
        ("physical_balance", 0.10),
        ("mental_workrate", 0.05),
    ),
    "kep": (
        ("physical_reaction", 0.45),
        ("physical_agility", 0.20),
        ("physical_balance", 0.15),
        ("mental_calmness", 0.10),
        ("physical_velocity", 0.10),
    ),
}

SKIN_MAP = {1: 0, 2: 1, 3: 3, 4: 5}
HAIR_STYLE_MAP = {
    "bald": 1,
    "short01": 2,
    "short02": 0,
    "medium01": 0,
    "medium02": 0,
    "long01": 3,
}
HAIR_COLOR_MAP = {"black": 0, "darkblonde": 3, "blonde": 3}


# Adapted translation of CalculateStat() in League-Soccer's src/utils.cpp and
# curve() in src/base/math/bluntmath.hpp. This modified importer compresses the
# normalized source values into this game's 1..20 attributes. The upstream
# license and attribution are recorded in THIRD_PARTY_NOTICES.md; raw profiles
# remain in the JSON for provenance.
def current_stat(base_stat: float, profile_stat: float, age: int) -> float:
    age_distance = min(abs(float(age) - 27.0), 13.0) / 13.0
    curve_source = 1.0 - age_distance * 0.5
    curved_age = (math.sin((curve_source - 0.5) * math.pi) * 0.5 + 0.5) * 2.0 - 1.0
    aged_base = base_stat * (curved_age * 0.5 + 0.5) * 1.2
    return min(1.0, max(0.01, profile_stat * 2.0 * aged_base))


def to_game_stamina(profile: dict[str, float], base_stat: float, age: int) -> float:
    return current_stat(base_stat, profile.get("physical_stamina", 0.55), age)


def to_game_stats(profile: dict[str, float], base_stat: float, age: int, is_keeper: bool) -> dict[str, int]:
    current = {key: current_stat(base_stat, value, age) for key, value in profile.items()}
    result: dict[str, int] = {}
    for stat, weights in STAT_WEIGHTS.items():
        if stat == "kep" and not is_keeper:
            # Outfielders have only a modest emergency-keeper rating in the target game.
            value = min(0.25, current.get("physical_reaction", 0.5))
        else:
            total_weight = sum(weight for _, weight in weights)
            value = sum(current.get(key, 0.5) * weight for key, weight in weights) / total_weight
        result[stat] = max(1, min(20, int(math.floor(1.0 + value * 19.0 + 0.5))))
    return result


def rgb_to_hex(value: str) -> str:
    channels = [max(0, min(255, int(part.strip()))) for part in value.split(",")]
    if len(channels) != 3:
        raise ValueError(f"Expected an RGB triplet, got {value!r}")
    return "#" + "".join(f"{channel:02x}" for channel in channels)


def generic_role(source_role: str, depth: float) -> str:
    role = source_role.strip().upper()
    if role == "GK":
        return "GK"
    if depth <= -0.45 or role.startswith(("D ", "D/", "SW", "CB", "LB", "RB")):
        return "DEF"
    if depth >= 0.45 or "ST" in role or "CF" in role or "F " in role:
        return "FWD"
    return "MID"


def parse_formation(xml: str) -> tuple[str, list[dict[str, Any]]]:
    rows = re.findall(r"<p(\d+)><position>(.*?)</position><role>(.*?)</role></p\d+>", xml)
    slots: list[dict[str, Any]] = []
    for number, position, source_role in rows:
        if int(number) == 1:
            continue
        x_text, z_text = position.split(",", maxsplit=1)
        depth, width = float(x_text), float(z_text)
        slots.append(
            {
                "role": generic_role(source_role, depth),
                "depth": depth,
                "width": width,
                "source_role": source_role.strip(),
            }
        )
    if len(slots) != 10:
        raise ValueError(f"Expected 10 outfield formation slots, found {len(slots)}")
    return "4-3-3", slots


def make_player(row: sqlite3.Row) -> dict[str, Any]:
    profile = {name: float(value) for name, value in re.findall(r"<([^/>]+)>([^<]+)</", row["profile_xml"] or "")}
    if not profile:
        raise ValueError(f"Player {row['id']} has no profile XML")
    firstname = str(row["firstname"] or "").strip()
    lastname = str(row["lastname"] or "").strip()
    name = (firstname + " " + lastname).strip() or f"Player {row['id']}"
    position = str(row["role"] or "").strip()
    order = int(row["formationorder"])
    age = int(row["age"] or 0)
    hair = str(row["hairstyle"] or "").strip().lower()
    hair_color = str(row["haircolor"] or "").strip().lower()
    skin_source = int(row["skincolor"] or 1)
    return {
        "source_id": int(row["id"]),
        "name": name,
        "source_role": position,
        "age": age,
        "base_stat": float(row["base_stat"] or 0.0),
        "stamina": to_game_stamina(profile, float(row["base_stat"] or 0.0), age),
        "height_m": float(row["height"] or 0.0),
        "weight_kg": float(row["weight"] or 0.0),
        "formation_order": order,
        "is_starter": order < 11,
        # This database has no shirt-number column; use its stable lineup order.
        "number": order + 1,
        "skin": SKIN_MAP.get(skin_source, 0),
        "hair": HAIR_STYLE_MAP.get(hair, 0),
        "hair_color": HAIR_COLOR_MAP.get(hair_color, 0),
        "beard": 0,
        "stats": to_game_stats(profile, float(row["base_stat"] or 0.0), age, position.upper() == "GK"),
        "profile": dict(sorted(profile.items())),
    }


def build(database_path: Path) -> dict[str, Any]:
    db = sqlite3.connect(database_path)
    db.row_factory = sqlite3.Row
    competitions: list[dict[str, Any]] = []
    competition_ids: set[int] = set()
    teams: list[dict[str, Any]] = []

    team_rows = db.execute(
        """SELECT t.id, t.name, t.shortname, t.color1, t.color2,
                  t.formation_xml, l.id AS competition_id, l.name AS competition,
                  c.name AS country
           FROM teams AS t
           JOIN leagues AS l ON l.id = t.league_id
           JOIN countries AS c ON c.id = l.country_id
           ORDER BY t.id"""
    ).fetchall()
    for row in team_rows:
        competition_id = int(row["competition_id"])
        if competition_id not in competition_ids:
            competition_ids.add(competition_id)
            competitions.append(
                {"source_id": competition_id, "name": str(row["competition"]), "country": str(row["country"])}
            )

        player_rows = db.execute(
            """SELECT id, firstname, lastname, role, age, base_stat, profile_xml,
                      skincolor, hairstyle, haircolor, height, weight, formationorder
               FROM players WHERE team_id = ? ORDER BY formationorder""",
            (int(row["id"]),),
        ).fetchall()
        players = [make_player(player) for player in player_rows]
        if len(players) != 18 or [p["formation_order"] for p in players] != list(range(18)):
            raise ValueError(f"Unexpected roster ordering/size for {row['name']}: {len(players)} players")
        label, slots = parse_formation(str(row["formation_xml"] or ""))
        teams.append(
            {
                "source_id": int(row["id"]),
                "name": str(row["name"] or "").strip(),
                "short": str(row["shortname"] or "").strip().upper(),
                "country": str(row["country"]),
                "competition": str(row["competition"]),
                "colors": [rgb_to_hex(str(row["color1"])), rgb_to_hex(str(row["color2"]))],
                "formation": {"label": label, "slots": slots},
                "players": players,
            }
        )

    db.close()
    return {
        "format_version": 1,
        "source": {
            "repository": SOURCE_REPOSITORY,
            "commit": SOURCE_COMMIT,
            "license": "Apache-2.0",
            "database": "data/databases/default/database.sqlite",
            "scope": "Team, competition, formation, and player roster data only; no source images, audio, animation, or C++ code are bundled.",
        },
        "competitions": competitions,
        "teams": teams,
    }


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    database = Path(sys.argv[1])
    output = Path(sys.argv[2])
    if not database.is_file():
        print(f"Database not found: {database}", file=sys.stderr)
        return 2
    output.parent.mkdir(parents=True, exist_ok=True)
    data = build(database)
    output.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {len(data['teams'])} clubs and {sum(len(team['players']) for team in data['teams'])} players to {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
