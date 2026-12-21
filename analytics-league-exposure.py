"""Phase 7.5.6i.2: diagnostic league-wide venue exposure reconciliation.

No production files are written. Uses official MLB regular-season player totals,
game logs and schedule venue IDs; prefers Savant three-year venue factors and
falls back to same-season factors. Missing factors are neutral estimates only
when at most 2% of a reconciled player's exposure is missing.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
import importlib.util
import json
import math
import os
from pathlib import Path
import random
import tempfile
import threading
import time
from urllib.error import HTTPError, URLError


TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
FIELDS = {"hitting": "plateAppearances", "pitching": "battersFaced"}
POLICY = "7.5.6i.2"


def load(name):
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).with_name(name + ".py")
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def count(value):
    if type(value) is int:
        n = value
    elif isinstance(value, str) and value.isdecimal():
        n = int(value)
    else:
        raise ValueError(f"Invalid integer count: {value!r}")
    if n < 0:
        raise ValueError(f"Negative count: {n}")
    return n


def positive(value):
    n = count(value)
    if not n:
        raise ValueError("Expected positive ID")
    return n


class RateLimitedFetch:
    """Limit concurrent MLB requests and retry transient HTTP/network failures."""

    def __init__(self, fetch, interval=0.25, attempts=3):
        self.fetch = fetch
        self.interval = interval
        self.attempts = attempts
        self.lock = threading.Lock()
        self.next_request = 0.0

    def __call__(self, *args, **kwargs):
        for attempt in range(self.attempts):
            with self.lock:
                delay = self.next_request - time.monotonic()
                if delay > 0:
                    time.sleep(delay)
                self.next_request = time.monotonic() + self.interval
            try:
                return self.fetch(*args, **kwargs)
            except HTTPError as exc:
                if exc.code not in (408, 429, 500, 502, 503, 504):
                    raise
                retry_after = exc.headers.get("Retry-After", "")
                if retry_after.isdecimal():
                    with self.lock:
                        self.next_request = max(
                            self.next_request,
                            time.monotonic() + min(120, int(retry_after))
                        )
                if attempt + 1 == self.attempts:
                    raise
            except (URLError, TimeoutError, ConnectionError, json.JSONDecodeError):
                if attempt + 1 == self.attempts:
                    raise
            time.sleep(2 ** attempt + random.random())


def schedule_venues(schedule):
    venues = {}
    for day in schedule["dates"]:
        for game in day["games"]:
            if game.get("gameType", "R") != "R":
                raise ValueError("Unexpected non-regular-season schedule game")
            game_id = positive(game["gamePk"])
            venue_id = game.get("venue", {}).get("id")
            if venue_id is None:
                # Postponed or incomplete records may have no venue. A game log
                # using one of them will explicitly fail reconciliation.
                continue
            venue_id = positive(venue_id)
            if game_id in venues and venues[game_id] != venue_id:
                raise ValueError(f"Conflicting schedule venue for game {game_id}")
            venues[game_id] = venue_id
    if not venues:
        raise ValueError("No schedule venues")
    return venues


def venue_factors(single, rolling, required_teams=TEAMS):
    factors = {}
    all_teams = set()
    for window, rows in ((1, single), (3, rolling)):
        seen = set()
        for row in rows:
            venue = positive(row["venue"])
            team = positive(row["team"])
            value = float(row["runs"])
            if venue in seen or team not in required_teams:
                raise ValueError("Duplicate venue or invalid factor team")
            if not math.isfinite(value) or not 0 < value < 300:
                raise ValueError("Invalid run factor")
            seen.add(venue)
            all_teams.add(team)
            factors[venue] = {
                "team": team, "name": row["name"], "runs": value,
                "window": window, "factorPA": positive(row["pa"])
            }
    if all_teams != required_teams:
        raise ValueError(f"Incomplete park factor team coverage: {sorted(required_teams - all_teams)}")
    return factors


def game_log_rows(response):
    blocks = response["stats"]
    if len(blocks) != 1:
        raise ValueError(f"Unexpected game log block count: {len(blocks)}")
    block = blocks[0]
    rows = block["splits"]
    if "totalSplits" in block and count(block["totalSplits"]) != len(rows):
        raise ValueError("Incomplete game log pagination")
    return rows


def exposure(rows, venues, field):
    weights = Counter()
    seen = set()
    for row in rows:
        game = positive(row["game"]["gamePk"])
        if game in seen:
            raise ValueError(f"Duplicate game {game}")
        seen.add(game)
        n = count(row["stat"][field])
        if n:
            if game not in venues:
                raise ValueError(f"No schedule venue for game {game}")
            weights[venues[game]] += n
    return weights


# The independent 2024 diagnostic reconciled both cases against official
# boxscores. Recheck the precise game and observed counts on every use.
# All other players, seasons, groups and duplicate games remain strict.
def boxscore_pa(fetch, game, pid):
    box = fetch(f"game/{game}/boxscore")
    result = {}
    for side in ("away", "home"):
        team = box["teams"][side]
        tid = positive(team["team"]["id"])
        if tid not in TEAMS or tid in result:
            raise ValueError("Invalid boxscore team IDs")
        matches = [p for p in team["players"].values()
                   if positive(p["person"]["id"]) == pid]
        if len(matches) > 1:
            raise ValueError("Duplicate player on boxscore side")
        pa = 0
        if matches:
            batting = matches[0]["stats"].get("batting", {})
            if batting:
                pa = count(batting["plateAppearances"])
        result[tid] = pa
    return result


def verified_exposure(fetch, year, group, pid, expected, rows, venues):
    corrections = []
    if (year, group, pid) == (2024, "hitting", 643376):
        game = 746942
        matching = [r for r in rows if positive(r["game"]["gamePk"]) == game]
        if len(matching) > 1:
            if len(matching) != 2 or venues.get(game) != 3:
                raise ValueError("Unexpected Jansen game structure or venue")
            logged = {}
            for row in matching:
                team = positive(row["team"]["id"])
                if team in logged:
                    raise ValueError("Repeated Jansen team in game log")
                logged[team] = count(row["stat"]["plateAppearances"])
            verified = boxscore_pa(fetch, game, pid)
            if logged != {111: 4, 141: 0} or verified != logged:
                raise ValueError("Jansen duplicate no longer matches verified boxscore")
            rows = [r for r in rows if positive(r["game"]["gamePk"]) != game]
            rows.append({"game": {"gamePk": game},
                         "stat": {"plateAppearances": sum(verified.values())}})
            corrections.append({
                "type": "verifiedTwoTeamGame", "game": game, "venue": 3,
                "boxscorePAByTeam": verified, "source": "MLB game boxscore",
            })
    weights = exposure(rows, venues, FIELDS[group])
    if (year, group, pid) == (2024, "hitting", 543257):
        actual = sum(weights.values())
        if actual == 244 and expected == 245:
            game = 746371
            matching = [r for r in rows if positive(r["game"]["gamePk"]) == game]
            if venues.get(game) != 2392:
                raise ValueError("Unexpected Grossman game venue")
            if any(count(r["stat"]["plateAppearances"]) != 0 for r in matching):
                raise ValueError("Grossman correction would double count exposure")
            verified = boxscore_pa(fetch, game, pid)
            positive_teams = {t for t, n in verified.items() if n > 0}
            if (sum(verified.values()) != 1 or len(positive_teams) != 1
                    or not positive_teams <= {118, 140, 145}):
                raise ValueError("Grossman missing PA no longer matches verified boxscore")
            if matching and positive(matching[0]["team"]["id"]) not in positive_teams:
                raise ValueError("Grossman game-log team differs from boxscore")
            weights[2392] += 1
            corrections.append({
                "type": "verifiedMissingPA", "game": game, "venue": 2392,
                "logPA": 0, "boxscorePA": 1, "boxscorePAByTeam": verified,
                "source": "MLB game boxscore",
            })
    return weights, corrections


def adjusted_index(weights, factors):
    total = sum(weights.values())
    missing = {venue: n for venue, n in weights.items() if venue not in factors}
    if not total or sum(missing.values()) * 100 > total * 2:
        return None, "unavailable", missing
    value = math.fsum(
        n * (factors[venue]["runs"] if venue in factors else 100.0)
        for venue, n in weights.items()
    ) / total
    return value, "estimated" if missing else "complete", missing


def player_record(fetch, year, group, pid, expected, venues, factors):
    field = FIELDS[group]
    response = fetch(
        f"people/{pid}/stats", stats="gameLog", group=group,
        season=year, gameType="R", sportIds=1, limit=1000
    )
    weights, corrections = verified_exposure(
        fetch, year, group, pid, expected, game_log_rows(response), venues
    )
    actual = sum(weights.values())
    value, status, missing = adjusted_index(weights, factors)
    reconciled = actual == expected
    return {
        "expectedExposure": expected,
        "reconciledExposure": actual,
        "reconciled": reconciled,
        "venueWeights": dict(sorted(weights.items())),
        "missingVenues": dict(sorted(missing.items())),
        "missingExposure": sum(missing.values()),
        "runIndex": value if reconciled else None,
        "status": status if reconciled else "unavailable",
        "corrections": corrections,
    }


def official_team_total(fetch, year, group):
    blocks = fetch(
        "teams/stats", stats="season", group=group,
        season=year, sportIds=1, gameType="R"
    )["stats"]
    rows = [row for block in blocks for row in block["splits"]]
    ids = [positive(row["team"]["id"]) for row in rows]
    if len(ids) != 30 or set(ids) != TEAMS:
        raise ValueError(f"Invalid {year} {group} team coverage")
    return sum(count(row["stat"][FIELDS[group]]) for row in rows)


def group_report(fetch, collect, year, group, venues, factors, workers):
    field = FIELDS[group]
    official = collect(fetch, year, group)
    expected = {pid: count(stat[field]) for pid, stat in official.items()}
    league = official_team_total(fetch, year, group)
    player_total = sum(expected.values())
    if not league or player_total != league:
        raise ValueError(
            f"{year} {group}: player/team {field} mismatch {player_total}/{league}"
        )
    active = {pid: n for pid, n in expected.items() if n > 0}
    print(
        f"{year} {group}: {len(active)} eligible players; "
        f"{len(expected) - len(active)} zero-exposure rows; "
        f"{field} {player_total}/{league} official totals",
        flush=True,
    )
    records = {}
    errors = {}
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {
            pool.submit(player_record, fetch, year, group, pid, n, venues, factors): pid
            for pid, n in active.items()
        }
        for i, future in enumerate(as_completed(futures), 1):
            pid = futures[future]
            try:
                row = future.result()
                records[pid] = row
                for correction in row["corrections"]:
                    print(f"EXPOSURE CORRECTION {year} {group} {pid}: "
                          f"{json.dumps(correction, sort_keys=True)}", flush=True)
                if not row["reconciled"]:
                    errors[pid] = (
                        f"Exposure mismatch: {row['reconciledExposure']}/{active[pid]}"
                    )
            except Exception as exc:
                errors[pid] = f"{type(exc).__name__}: {exc}"
            if pid in errors:
                print(f"REVIEW {year} {group} {pid}: {errors[pid]}", flush=True)
            if i % 50 == 0 or i == len(futures):
                print(f"PROGRESS {year} {group}: {i}/{len(futures)}", flush=True)
    status = Counter(row["status"] for row in records.values())
    missing_venues = Counter()
    for row in records.values():
        missing_venues.update(row["missingVenues"])
    actual = sum(row["reconciledExposure"] for row in records.values())
    report = {
        "field": field,
        "officialPlayers": len(expected),
        "positiveExposurePlayers": len(active),
        "zeroExposurePlayers": len(expected) - len(active),
        "officialTeamTotal": league,
        "officialPlayerTotal": player_total,
        "gameLogTotal": actual,
        "recordsReconciled": sum(row["reconciled"] for row in records.values()),
        "statusCounts": dict(status),
        "missingVenueExposure": dict(sorted(missing_venues.items())),
        "errors": dict(sorted(errors.items())),
        "players": dict(sorted(records.items())),
    }
    print(
        f"SUMMARY {year} {group}: {report['recordsReconciled']}/{len(active)} reconciled; "
        f"{field} {actual}/{league}; statuses={dict(status)}; errors={len(errors)}",
        flush=True,
    )
    print(f"MISSING VENUES {year} {group}: {dict(missing_venues)}", flush=True)
    for pid in (592450, 665742, 543037, 660271):
        if pid in records:
            row = records[pid]
            print(
                f"SAMPLE {year} {group} {pid}: "
                f"index={row['runIndex']} status={row['status']} "
                f"missing={row['missingExposure']}/{row['expectedExposure']}",
                flush=True,
            )
    return report


def atomic_json(path, payload):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w", dir=path.parent, encoding="utf-8", delete=False
        ) as file:
            tmp = Path(file.name)
            json.dump(payload, file, allow_nan=False, indent=2)
            file.write("\n")
            file.flush()
            os.fsync(file.fileno())
        os.replace(tmp, path)
    finally:
        if tmp is not None:
            tmp.unlink(missing_ok=True)


def fixtures():
    def throws(fn):
        try:
            fn()
        except ValueError:
            return
        raise AssertionError("Expected rejection")

    games = {"dates": [{"games": [
        {"gamePk": 1, "venue": {"id": 10}, "gameType": "R"},
        {"gamePk": 2, "venue": {"id": 20}, "gameType": "R"},
        {"gamePk": 3, "venue": {"id": 10}, "gameType": "R"},
    ]}]}
    venues = schedule_venues(games)
    assert venues == {1: 10, 2: 20, 3: 10}

    one = [{"venue": 10, "team": 1, "runs": 104, "name": "A", "pa": 100},
           {"venue": 20, "team": 2, "runs": 99, "name": "B", "pa": 100}]
    three = [{"venue": 10, "team": 1, "runs": 110, "name": "A", "pa": 300}]
    factors = venue_factors(one, three, {1, 2})
    assert factors[10]["runs"] == 110 and factors[10]["window"] == 3
    assert factors[20]["runs"] == 99 and factors[20]["window"] == 1
    throws(lambda: venue_factors(one[:1], three, {1, 2}))
    throws(lambda: venue_factors(one + one[:1], three, {1, 2}))

    rows = [
        {"game": {"gamePk": game}, "stat": {"plateAppearances": n}}
        for game, n in ((1, 4), (2, 3), (3, 5))
    ]
    weights = exposure(rows, venues, "plateAppearances")
    assert weights == {10: 9, 20: 3}
    throws(lambda: exposure(rows + rows[:1], venues, "plateAppearances"))
    throws(lambda: exposure(rows, {1: 10, 2: 20}, "plateAppearances"))
    throws(lambda: count(True))
    throws(lambda: count(1.5))
    throws(lambda: count(-1))
    throws(lambda: game_log_rows({"stats": [{"splits": rows, "totalSplits": 4}]}))

    index, status, missing = adjusted_index({10: 98, 999: 2}, factors)
    assert math.isclose(index, 109.8) and status == "estimated" and missing == {999: 2}
    assert adjusted_index({10: 97, 999: 3}, factors) == (None, "unavailable", {999: 3})
    assert adjusted_index({10: 100}, factors) == (110, "complete", {})
    assert adjusted_index({}, factors) == (None, "unavailable", {})

    def fake(*args, **kwargs):
        return {"stats": [{"splits": rows, "totalSplits": 3}]}

    verified = player_record(fake, 2025, "hitting", 123, 12, venues, factors)
    assert verified["reconciled"] and math.isclose(verified["runIndex"], 107.25)
    assert verified["status"] == "complete"
    mismatch = player_record(fake, 2025, "hitting", 123, 13, venues, factors)
    assert not mismatch["reconciled"] and mismatch["runIndex"] is None
    assert mismatch["status"] == "unavailable"

    # Independently verify pitching BF, zero exposure and league reconciliation.
    def fake_pitching(path, **kwargs):
        if path == "teams/stats":
            return {"stats": [{"splits": [
                {"team": {"id": t}, "stat": {"battersFaced": 8 if t == 108 else 0}}
                for t in sorted(TEAMS)
            ]}]}
        return {"stats": [{"splits": [
            {"game": {"gamePk": 1}, "stat": {"battersFaced": 5}},
            {"game": {"gamePk": 2}, "stat": {"battersFaced": 3}},
        ]}]}

    def fake_collect(*args):
        return {123: {"battersFaced": 8}, 124: {"battersFaced": 0}}

    report = group_report(fake_pitching, fake_collect, 2025, "pitching", venues, factors, 1)
    assert report["recordsReconciled"] == 1
    assert report["zeroExposurePlayers"] == 1
    assert report["gameLogTotal"] == report["officialTeamTotal"] == 8
    assert not report["errors"]
    print("PASS league-wide park exposure fixtures", flush=True)

    def log(game, team, pa):
        return {"game": {"gamePk": game}, "team": {"id": team},
                "stat": {"plateAppearances": pa}}

    def box(pid, by_team):
        return {"teams": {
            side: {"team": {"id": t}, "players": {
                f"ID{pid}": {"person": {"id": pid},
                            "stats": {"batting": {"plateAppearances": n}}}
            }} for side, (t, n) in zip(("away", "home"), by_team.items())
        }}

    def exception_fetch(path):
        if path == "game/746942/boxscore":
            return box(643376, {111: 4, 141: 0})
        if path == "game/746371/boxscore":
            return box(543257, {140: 1, 117: 0})
        raise AssertionError("Unexpected exception fetch")

    ev = {746942: 3, 746371: 2392, 1: 10, 2: 20}
    jrows = [log(746942, 111, 4), log(746942, 141, 0), log(1, 111, 320)]
    jw, jc = verified_exposure(exception_fetch, 2024, "hitting", 643376, 324, jrows, ev)
    assert jw == {3: 4, 10: 320} and len(jc) == 1
    throws(lambda: verified_exposure(exception_fetch, 2025, "hitting", 643376, 324, jrows, ev))
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 643376, 324,
                                     [log(746942, 111, 4), log(746942, 111, 0)], ev))
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 643376, 324,
                                     jrows + [jrows[-1]], ev))
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 643376, 324,
                                     jrows, ev | {746942: 99}))
    throws(lambda: verified_exposure(lambda _: box(643376, {111: 3, 141: 0}),
                                     2024, "hitting", 643376, 324, jrows, ev))
    grows = [log(1, 140, 244)]
    gw, gc = verified_exposure(exception_fetch, 2024, "hitting", 543257, 245, grows, ev)
    assert gw == {10: 244, 2392: 1} and len(gc) == 1
    assert verified_exposure(exception_fetch, 2024, "hitting", 543257, 245,
                             grows + [log(746371, 140, 0)], ev)[0] == gw
    def no_fetch(*_):
        raise AssertionError("Should not fetch an exception boxscore")
    assert verified_exposure(no_fetch, 2024, "hitting", 543257, 245,
                             grows + [log(746371, 140, 1)], ev) == (gw, [])
    assert verified_exposure(no_fetch, 2024, "hitting", 543257, 246, grows, ev) == ({10: 244}, [])
    assert verified_exposure(no_fetch, 2025, "hitting", 543257, 245, grows, ev) == ({10: 244}, [])
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 543257, 245,
                                     [log(1, 140, 243), log(746371, 140, 1)], ev))
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 543257, 245,
                                     grows, ev | {746371: 99}))
    throws(lambda: verified_exposure(lambda _: box(543257, {140: 2, 117: 0}),
                                     2024, "hitting", 543257, 245, grows, ev))
    throws(lambda: verified_exposure(exception_fetch, 2024, "hitting", 543257, 245,
                                     grows + [log(746371, 145, 0)], ev))
    def patched_player_fetch(path, **kwargs):
        if path.startswith("game/"):
            return exception_fetch(path)
        return {"stats": [{"splits": grows}]}
    corrected = player_record(patched_player_fetch, 2024, "hitting", 543257, 245,
                              ev, factors | {2392: {"runs": 100}})
    assert corrected["reconciled"] and corrected["reconciledExposure"] == 245
    assert corrected["corrections"] == gc
    print("PASS verified 2024 exposure exception fixtures", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--season", type=int, default=2025)
    parser.add_argument("--workers", type=int, choices=range(1, 5), default=4)
    parser.add_argument("--output", default="park-exposure-report.json")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    fixtures()
    if args.self_test:
        return
    if not 2024 <= args.season <= datetime.now(timezone.utc).year:
        raise ValueError("Season must be 2024 through the current year")
    api = load("analytics-constants")
    parks = load("analytics-park-factors")
    publisher = load("publish-analytics")
    fetch = RateLimitedFetch(api.fetch)
    year = args.season
    schedule = fetch("schedule", sportId=1, season=year, gameType="R")
    venues = schedule_venues(schedule)
    park_fetch = RateLimitedFetch(parks.fetch)
    factors = venue_factors(park_fetch(year, 1), park_fetch(year, 3))
    print(
        f"SEASON {year}: {len(venues)} schedule games with venues; "
        f"{len(factors)} factor venues; 30/30 team coverage", flush=True,
    )
    payload = {
        "schema": 1,
        "policyVersion": POLICY,
        "season": year,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "diagnosticOnly": True,
        "venueFactors": factors,
        "groups": {},
        "reconciliationPassed": False,
    }
    for group in FIELDS:
        payload["groups"][group] = group_report(
            fetch, publisher.collect, year, group, venues, factors, args.workers
        )
        atomic_json(args.output, payload)
    passed = all(
        not row["errors"]
        and row["recordsReconciled"] == row["positiveExposurePlayers"]
        and row["gameLogTotal"] == row["officialTeamTotal"]
        for row in payload["groups"].values()
    )
    payload["reconciliationPassed"] = passed
    payload["generatedAt"] = datetime.now(timezone.utc).isoformat()
    atomic_json(args.output, payload)
    if not passed:
        raise SystemExit("REVIEW REQUIRED — league exposure reconciliation failed")
    print("PASS LEAGUE EXPOSURE RECONCILIATION — factor coverage review follows", flush=True)


if __name__ == "__main__":
    main()
