"""Phase 7.5.6j.1: diagnostic Baseball Central park-adjusted pitching.

Input: reconciled 7.5.6i.2 venue exposure report, official regular-season
MLB player/team pitching counts. No production publication.
BC indices use an MLB-wide baseline and actual BF-weighted run factors;
they are not exact Baseball-Reference ERA+ or FanGraphs FIP- values.
"""
import argparse
from collections import Counter
from datetime import datetime, timezone
import importlib.util
import json
import math
from pathlib import Path

POLICY = "7.5.6j.1"
EXPOSURE_POLICY = "7.5.6i.2"
TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
PITCH_FIELDS = ("earnedRuns", "homeRuns", "baseOnBalls", "hitByPitch",
                "strikeOuts", "outs", "battersFaced")
GROUPS = {"hitting": "plateAppearances", "pitching": "battersFaced"}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def count(value):
    if type(value) is int:
        n = value
    elif isinstance(value, str) and value.isdecimal():
        n = int(value)
    else:
        raise ValueError(f"Invalid count: {value!r}")
    require(n >= 0, "Negative count")
    return n


def positive(value):
    n = count(value)
    require(n > 0, "Expected positive count or ID")
    return n


def finite(value):
    require(type(value) in (int, float) and math.isfinite(value),
            f"Invalid numeric value: {value!r}")
    return float(value)


def load(name):
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_json(path):
    def unique_pairs(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"Duplicate JSON key {key}")
            result[key] = value
        return result
    return json.loads(Path(path).read_text(encoding="utf-8"),
                      object_pairs_hook=unique_pairs,
                      parse_constant=lambda value: (_ for _ in ()).throw(ValueError(value)))


def validate_exposure(report, year):
    require(report["schema"] == 1 and report["policyVersion"] == EXPOSURE_POLICY,
            "Unexpected park exposure schema or policy")
    require(type(report["season"]) is int and report["season"] == year,
            "Exposure season mismatch")
    require(report["diagnosticOnly"] is True and report["reconciliationPassed"] is True,
            "Exposure has not passed reconciliation")
    stamp = datetime.fromisoformat(report["generatedAt"])
    require(stamp.tzinfo is not None and stamp <= datetime.now(timezone.utc),
            "Invalid exposure generation timestamp")
    factors = report["venueFactors"]
    require(isinstance(factors, dict) and factors, "Missing park factors")
    team_ids = set()
    for venue, raw in factors.items():
        positive(venue)
        team_ids.add(positive(raw["team"]))
        require(0 < finite(raw["runs"]) < 300, "Invalid run factor")
        positive(raw["factorPA"])
        require(raw["window"] in (1, 3), "Invalid factor window")
    require(team_ids == TEAMS, "Incomplete park-factor team coverage")
    require(set(report["groups"]) == set(GROUPS), "Missing exposure group")
    totals = {}
    for group, field in GROUPS.items():
        g = report["groups"][group]
        require(g["field"] == field and not g["errors"], f"{group}: unresolved error")
        players = g["players"]
        expected = positive(g["positiveExposurePlayers"])
        require(len(players) == expected == count(g["recordsReconciled"]),
                f"{group}: incomplete player coverage")
        require(count(g["officialPlayers"]) == expected + count(g["zeroExposurePlayers"]),
                f"{group}: inconsistent player totals")
        statuses, missing_all = Counter(), Counter()
        total = 0
        for pid, p in players.items():
            positive(pid)
            weights = p["venueWeights"]
            for venue, n in weights.items():
                positive(venue)
                positive(n)
            exposure = sum(weights.values())
            require(exposure == positive(p["expectedExposure"]) ==
                    positive(p["reconciledExposure"]) and p["reconciled"] is True,
                    f"{group} {pid}: invalid exposure")
            missing = {v: n for v, n in weights.items() if v not in factors}
            m = sum(missing.values())
            require(missing == p["missingVenues"] and m == count(p["missingExposure"]),
                    f"{group} {pid}: incorrect missing factor accounting")
            status = "complete" if m == 0 else "estimated" if m * 100 <= 2 * exposure else "unavailable"
            require(p["status"] == status, f"{group} {pid}: incorrect factor status")
            if status == "unavailable":
                require(p["runIndex"] is None, f"{group} {pid}: unsafe park estimate")
            else:
                index = math.fsum(n * (factors[v]["runs"] if v in factors else 100)
                                  for v, n in weights.items()) / exposure
                require(math.isclose(finite(p["runIndex"]), index, rel_tol=1e-12, abs_tol=1e-10),
                        f"{group} {pid}: incorrect park factor")
            statuses[status] += 1
            missing_all.update(missing)
            total += exposure
        require(dict(statuses) == g["statusCounts"] and
                dict(missing_all) == g["missingVenueExposure"],
                f"{group}: inconsistent coverage summary")
        require(total == positive(g["officialTeamTotal"]) ==
                positive(g["officialPlayerTotal"]) == positive(g["gameLogTotal"]),
                f"{group}: league exposure mismatch")
        totals[group] = total
        print(f"EXPOSURE VERIFIED {year} {group}: {expected} players, "
              f"{total} exposure, factor coverage={100*(total-sum(missing_all.values()))/total:.4f}%",
              flush=True)
    require(totals["hitting"] == totals["pitching"], "League PA and BF differ")
    return report["groups"]["pitching"]


def counts(row):
    return {f: count(row[f]) for f in PITCH_FIELDS}


def aggregate(rows):
    total = dict.fromkeys(PITCH_FIELDS, 0)
    for row in rows:
        for f, n in counts(row).items():
            total[f] += n
    return total


def fip_numerator(p):
    return 13 * p["homeRuns"] + 3 * (p["baseOnBalls"] + p["hitByPitch"]) - 2 * p["strikeOuts"]


def league_baseline(team_totals):
    outs = positive(team_totals["outs"])
    era = 27 * positive(team_totals["earnedRuns"]) / outs
    constant = era - 3 * fip_numerator(team_totals) / outs
    fip = 3 * fip_numerator(team_totals) / outs + constant
    require(era > 0 and math.isfinite(constant) and math.isclose(fip, era),
            "Invalid league pitching baseline")
    return {"ERA": era, "FIP": fip, "FIPConstant": constant}


def raw_rates(p, baseline):
    p = counts(p)
    if not p["outs"]:
        return None, None
    return (27 * p["earnedRuns"] / p["outs"],
            3 * fip_numerator(p) / p["outs"] + baseline["FIPConstant"])


def indices(era, fip, baseline, park):
    """Both scale to 100 at the neutral MLB baseline.
    Ratio-based actual venue correction, not a vendor formula replication.
    ERA+ at ERA=0 is undefined; a finite negative FIP is retained.
    """
    if park is None or era is None or fip is None:
        return None, None
    park_multiplier = finite(park) / 100
    require(0 < park_multiplier < 3, "Invalid park multiplier")
    era = finite(era)
    fip = finite(fip)
    require(era >= 0 and baseline["ERA"] > 0 and baseline["FIP"] > 0,
            "Invalid pitching rates")
    era_plus = 100 * baseline["ERA"] * park_multiplier / era if era > 0 else None
    fip_minus = 100 * fip / (baseline["FIP"] * park_multiplier)
    require(era_plus is None or math.isfinite(era_plus), "Nonfinite ERA+")
    require(math.isfinite(fip_minus), "Nonfinite FIP-")
    return era_plus, fip_minus


def calculate_players(official, team_totals, exposure):
    baseline = league_baseline(team_totals)
    official = {str(positive(pid)): counts(s) for pid, s in official.items()}
    totals = aggregate(official.values())
    differences = {f: {"players": totals[f], "teams": team_totals[f]}
                   for f in PITCH_FIELDS if totals[f] != team_totals[f]}
    # Retain the existing verified policy: team earned runs and summed
    # individual earned runs can differ; all other totals must reconcile.
    warnings = []
    for field, diff in differences.items():
        if field == "earnedRuns" and diff["players"] > diff["teams"]:
            warnings.append({"type": "individualTeamEarnedRuns", "detail": diff})
        else:
            raise ValueError(f"Pitching totals mismatch {field}: {diff}")

    positive_bf = {pid for pid, p in official.items() if p["battersFaced"] > 0}
    require(positive_bf == set(exposure["players"]), "Player BF coverage changed since exposure report")
    require(len(official) == exposure["officialPlayers"] and
            totals["battersFaced"] == exposure["officialTeamTotal"],
            "League player or BF coverage changed since exposure report")
    records = {}
    metric_counts = Counter()
    reasons = Counter()
    for pid, p in official.items():
        row = exposure["players"].get(pid)
        bf = p["battersFaced"]
        if row is not None:
            require(bf == row["expectedExposure"], f"Player {pid}: official BF changed")
        status = row["status"] if row is not None else "noExposure"
        park = row["runIndex"] if row is not None else None
        era, fip = raw_rates(p, baseline)
        era_plus, fip_minus = indices(era, fip, baseline, park)
        reason_era = ("noInnings" if era is None else "noParkFactor" if park is None
                      else "zeroERA" if era == 0 else None)
        reason_fip = "noInnings" if fip is None else "noParkFactor" if park is None else None
        for label, value, reason in (("BCERAPlus", era_plus, reason_era),
                                     ("BCFIPMinus", fip_minus, reason_fip)):
            require((value is None) == (reason is not None), f"Player {pid}: inconsistent {label}")
            if value is not None:
                metric_counts[label] += 1
            else:
                reasons[f"{label}:{reason}"] += 1
        records[pid] = {
            "outs": p["outs"], "battersFaced": bf,
            "ERA": era, "FIP": fip,
            "runParkIndex": park, "parkStatus": status,
            "missingExposure": row["missingExposure"] if row is not None else None,
            "BCERAPlus": era_plus, "BCFIPMinus": fip_minus,
            "ERAPlusUnavailableReason": reason_era,
            "FIPMinusUnavailableReason": reason_fip,
        }
    return {"baseline": baseline, "teamTotals": team_totals, "playerTotals": totals,
            "warnings": warnings, "metricCounts": dict(metric_counts),
            "unavailableReasons": dict(reasons), "players": records}


def fixtures():
    def expect_error(fn):
        try:
            fn()
        except ValueError:
            return
        raise AssertionError("Expected validation failure")

    # Neutral baseline 4.00: a 4.00 ERA/FIP = 100/100.
    base = {"ERA": 4.0, "FIP": 4.0, "FIPConstant": 3.0}
    assert indices(4.0, 4.0, base, 100) == (100.0, 100.0)
    assert indices(2.0, 2.0, base, 100) == (200.0, 50.0)
    high = indices(4.0, 4.0, base, 110)
    low = indices(4.0, 4.0, base, 90)
    assert high[0] > 100 > low[0] and high[1] < 100 < low[1]
    assert math.isclose(high[0], 110) and math.isclose(high[1], 100/1.1)
    assert indices(0.0, -1.0, base, 100) == (None, -25.0)
    assert indices(4.0, 4.0, base, None) == (None, None)
    assert indices(None, None, base, 100) == (None, None)
    expect_error(lambda: indices(4.0, 4.0, base, 0))
    expect_error(lambda: indices(4.0, 4.0, base, float("nan")))

    a = dict(earnedRuns=4, homeRuns=1, baseOnBalls=2,
             hitByPitch=0, strikeOuts=8, outs=27, battersFaced=36)
    b = dict(earnedRuns=0, homeRuns=0, baseOnBalls=0,
             hitByPitch=0, strikeOuts=2, outs=2, battersFaced=2)
    c = dict(earnedRuns=1, homeRuns=0, baseOnBalls=1,
             hitByPitch=0, strikeOuts=0, outs=0, battersFaced=1)
    official = {1: a, 2: b, 3: c}
    team = aggregate(official.values())
    exposure = {"players": {
        "1": {"expectedExposure": 36, "runIndex": 100, "status": "complete", "missingExposure": 0},
        "2": {"expectedExposure": 2, "runIndex": 100, "status": "complete", "missingExposure": 0},
        "3": {"expectedExposure": 1, "runIndex": None, "status": "unavailable", "missingExposure": 1},
    }, "officialPlayers": 3, "officialTeamTotal": 39}

    result = calculate_players(official, team, exposure)
    assert math.isclose(raw_rates(team, result["baseline"])[1], result["baseline"]["ERA"])
    assert math.isclose(result["players"]["1"]["ERA"], 4.0)
    # Two outs are 2/3 of an inning, never 0.2 innings.
    assert result["players"]["2"]["ERAPlusUnavailableReason"] == "zeroERA"
    assert result["players"]["2"]["BCFIPMinus"] is not None
    assert result["players"]["3"]["FIPMinusUnavailableReason"] == "noInnings"
    expect_error(lambda: calculate_players(official, dict(team, homeRuns=2), exposure))
    expect_error(lambda: calculate_players(official, team, dict(exposure, officialTeamTotal=40)))
    with_warning = calculate_players(official, dict(team, earnedRuns=4), exposure)
    assert with_warning["warnings"][0]["type"] == "individualTeamEarnedRuns"
    print("PASS park-adjusted pitching calculation fixtures", flush=True)
    print("PASS exact-outs, zero ERA, negative FIP and unavailable factor fixtures", flush=True)
    print("PASS player/team reconciliation fixtures", flush=True)


def resolve_season(requested):
    today = datetime.now(timezone.utc).year
    if requested:
        require(requested.isdecimal() and 2024 <= int(requested) <= today,
                f"Season must be 2024 through {today}")
        return int(requested)
    api = load("analytics-constants")
    for year in (today, today - 1):
        if year >= 2024 and api.season_data(year) is not None:
            return year
    raise ValueError("No current or previous season with verified playing time")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--season", default="")
    p.add_argument("--resolve-season", action="store_true")
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--verify-exposure-only", action="store_true")
    p.add_argument("--exposure", default="park-exposure-report.json")
    p.add_argument("--output", default="park-pitching-review.json")
    args = p.parse_args()
    if args.resolve_season:
        print(resolve_season(args.season))
        return
    fixtures()
    if args.self_test:
        return
    report = read_json(args.exposure)
    year = resolve_season(args.season or str(report["season"]))
    exposure = validate_exposure(report, year)
    if args.verify_exposure_only:
        print("PASS EXPOSURE INPUT", year, flush=True)
        return
    exp = load("analytics-league-exposure")
    api = load("analytics-constants")
    publisher = load("publish-analytics")
    fetch = exp.RateLimitedFetch(api.fetch)
    blocks = fetch("teams/stats", stats="season", group="pitching",
                   season=year, sportIds=1, gameType="R")["stats"]
    rows = [r for b in blocks for r in b["splits"]]
    require(len(rows) == 30 and {positive(r["team"]["id"]) for r in rows} == TEAMS,
            "Incomplete official pitching team coverage")
    team_totals = aggregate(r["stat"] for r in rows)
    official = publisher.collect(fetch, year, "pitching")
    result = calculate_players(official, team_totals, exposure)
    payload = {"schema": 1, "policyVersion": POLICY, "season": year,
               "diagnosticOnly": True, "generatedAt": datetime.now(timezone.utc).isoformat(),
               "exposureGeneratedAt": report["generatedAt"],
               "method": {
                  "baseline": "MLB team totals (not separate AL/NL)",
                  "park": "actual venue BF-weighted Savant run factors",
                  "BCERAPlus": "100 * MLB ERA * (runParkIndex/100) / player ERA",
                  "BCFIPMinus": "100 * player FIP / (MLB FIP * (runParkIndex/100))",
                  "fip": "existing Baseball Central FIP numerator and MLB seasonal constant",
                  "note": "BC estimates; not exact vendor ERA+ or FIP-",
               }, **result}
    exp.atomic_json(args.output, payload)
    print("LEAGUE BASELINE:", json.dumps(result["baseline"]), flush=True)
    print("PITCHING WARNINGS:", json.dumps(result["warnings"]), flush=True)
    print("AVAILABLE METRICS:", json.dumps(result["metricCounts"]), flush=True)
    print("UNAVAILABLE REASONS:", json.dumps(result["unavailableReasons"]), flush=True)
    for pid in ("543037", "660271", "592332", "669203", "605400"):
        if pid in result["players"]:
            print(f"SAMPLE {year} {pid}: {json.dumps(result['players'][pid])}", flush=True)
    print(f"PASS BC PARK-ADJUSTED PITCHING: {year}; {len(official)} players", flush=True)


if __name__ == "__main__":
    main()
