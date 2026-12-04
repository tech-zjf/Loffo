"""Audit validated Loffo idle groups for one candidate. Group indices refer to the same report."""
from collections import defaultdict
import json


MODES = ("reading", "unified", "side-by-side")
DISTINCT_BRANDS = {f"Lof{i:02d}" for i in range(5)}


def fixture_identity(document):
    return json.dumps({k: v for k, v in document.items() if k not in ("mode", "visibleLineIndex", "editorViewports")},
                      sort_keys=True)


def family_report(entries, groups, configurations, rounds):
    cells = []
    for configuration in configurations:
        for mode in MODES:
            indices = [idx for idx, config, view in entries if (config, view) == (configuration, mode)]
            # Different geometries or visible lines remain different validated groups.
            observed = max((groups[i]["counts"]["loffo"] for i in indices), default=0)
            cells.append(dict(configuration=configuration, mode=mode, groupIndices=indices,
                              bestMatchingRounds=observed, missingRounds=max(0, rounds - observed)))
    return dict(cells=cells, missingRounds=sum(c["missingRounds"] for c in cells))


def control_pairs(entries, groups):
    """Compare medians of independent launches; accept only identical document and display geometry."""
    singles = []
    for i, config, _ in entries:
        g = groups[i]
        if config == "single" and g["status"] == "measured":
            singles.append((i, g["windows"][0]))
    pairs = []
    for i, config, mode in entries:
        g = groups[i]
        if config != "fiveShared" or g["status"] != "measured":
            continue
        windows = g["windows"]
        documents = g.get("documents", [window["document"] for window in windows])
        if g.get("windowCount", len(windows)) != 5 or len(windows) != 1 or any(
                doc["root"] != documents[0]["root"] for doc in documents
        ):
            continue
        for one, control in singles:
            if control not in windows:
                continue
            difference = {}
            for key in ("initialPhysicalFootprintBytes", "terminalPhysicalFootprintBytes"):
                baseline = groups[one]["metrics"][key]["median"]["loffo"]
                difference[key] = (g["metrics"][key]["median"]["loffo"] - baseline) / 4
            pairs.append(dict(mode=mode, oneWindowGroup=one, fiveWindowGroup=i,
                              meanAdditionalWindowBytes=difference))
    return pairs


def candidate_matrix(groups, candidate, rounds):
    sessions = defaultdict(lambda: defaultdict(list))
    ineligible = []
    for i, group in enumerate(groups):
        if group["binarySHA256"] != candidate:
            continue
        windows = group["windows"]
        documents = group.get("documents", [window["document"] for window in windows])
        window_count = group.get("windowCount", len(windows))
        window_policy = group.get("windowPolicy", "five-visible-unobstructed")
        if group["environment"]["powerSource"] != "AC Power":
            ineligible.append(dict(groupIndex=i, reason="Candidate measurements require AC power at both endpoints"))
            continue
        # The summarizer only includes these sizes after validating matching native endpoint reports.
        if any("editorViewports" not in document for document in documents):
            ineligible.append(dict(groupIndex=i, reason="Candidate measurements require verified native viewport endpoints"))
            continue
        displays = {(w["id"], w["refreshHz"]) for w in windows}
        fixtures = tuple(sorted({fixture_identity(document) for document in documents}))
        modes = {document["mode"] for document in documents}
        if len(displays) != 1 or len(modes) != 1 or len(windows) != 1:
            ineligible.append(dict(groupIndex=i, reason="Mixed display, refresh rate or document mode"))
            continue
        if window_count == 1:
            config = "single"
        elif window_count == 5 and len(fixtures) == 1:
            config = "fiveShared"
        elif window_count == 5 and len({document["root"] for document in documents}) == 5 and {
            document["brand"] for document in documents
        } == DISTINCT_BRANDS:
            config = "fiveDistinct"
        else:
            ineligible.append(dict(groupIndex=i, reason="Five distinct repositories require variants 0 through 4"))
            continue
        if config != "single" and window_policy != "five-visible-unobstructed":
            ineligible.append(dict(
                groupIndex=i,
                reason="Formal five-window gates require five unobstructed project windows; cohort diagnostics are excluded"))
            continue
        display, hz = next(iter(displays))
        session = (group["version"], json.dumps(group["environment"], sort_keys=True), display, hz)
        sessions[session][fixtures].append((i, config, next(iter(modes))))

    results = []
    required = 9 * rounds
    for families in sessions.values():
        shared, distinct = [], []
        for fixtures, entries in families.items():
            if len(fixtures) == 1:
                report = family_report(entries, groups, ("single", "fiveShared"), rounds)
                report["footprintControls"] = control_pairs(entries, groups)
                shared.append(report)
            else:
                distinct.append(family_report(entries, groups, ("fiveDistinct",), rounds))
        # Include empty cells when only one class of fixture has been measured.
        if not shared:
            shared.append(dict(family_report([], groups, ("single", "fiveShared"), rounds), footprintControls=[]))
        if not distinct:
            distinct.append(family_report([], groups, ("fiveDistinct",), rounds))
        missing = min(f["missingRounds"] for f in shared) + min(f["missingRounds"] for f in distinct)
        controlled = [f for f in shared if any(p["mode"] == "reading" for p in f["footprintControls"])]
        complete = missing == 0 and any(f["missingRounds"] == 0 for f in controlled)
        first_group = next(iter(families.values()))[0][0]
        results.append(dict(referenceGroupIndex=first_group, singleAndSharedFixtures=shared, fiveDistinctFixtures=distinct,
                            missingRounds=missing, matchedReadingControl=bool(controlled), complete=complete))
    unobserved = [] if results else family_report([], groups, ("single", "fiveShared", "fiveDistinct"), rounds)["cells"]
    return dict(binarySHA256=candidate, requiredRounds=required, roundsPerCell=rounds, sessions=results,
                unobservedCells=unobserved, ineligibleGroups=ineligible,
                missingRounds=min((s["missingRounds"] for s in results), default=required),
                complete=any(s["complete"] for s in results))
