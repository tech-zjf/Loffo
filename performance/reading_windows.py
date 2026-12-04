"""Document-window checks shared by live capture and offline aggregation."""
import math


def edges(rectangle):
    (x, y), (w, h) = rectangle
    if not all(type(n) in (int, float) and math.isfinite(n) for n in (x, y, w, h)) or min(w, h) <= 0:
        raise ValueError("Window bounds are invalid")
    return x, y, x + w, y + h


def contains(outer, inner, *, padding=0):
    return (outer[0] - padding <= inner[0] and outer[1] - padding <= inner[1]
            and outer[2] + padding >= inner[2] and outer[3] + padding >= inner[3])


def auxiliary_titlebars(state, document_numbers):
    """Only exempt a target-owned surface that tightly encloses its document's three AX titlebar buttons."""
    windows = {window["number"]: edges(window["bounds"]) for window in state["windows"]}
    auxiliaries = {}
    for row in state.get("documentTitlebars", []):
        document = row["documentNumber"]
        if document not in document_numbers or document not in windows or len(row["buttonBounds"]) != 3:
            continue
        buttons = [edges(rect) for rect in row["buttonBounds"]]
        cluster = (min(b[0] for b in buttons), min(b[1] for b in buttons),
                   max(b[2] for b in buttons), max(b[3] for b in buttons))
        for number, bounds in windows.items():
            if (number not in document_numbers and contains(windows[document], bounds)
                    and contains(bounds, cluster) and contains(cluster, bounds, padding=5)):
                auxiliaries[number] = document
    return auxiliaries


def is_safe_dock_backdrop(overlap, window, display, dock_pid):
    """Ignore only Dock's full-display backing surface outside the OS-reserved visible area."""
    if (not isinstance(dock_pid, int) or dock_pid <= 0 or overlap.get("ownerPID") != dock_pid
            or overlap.get("layer") != 20):
        return False
    try:
        screen = edges(display["frame"])
        visible = edges(display["visibleFrame"])
        backdrop = edges(overlap["bounds"])
        document = edges(window["bounds"])
    except (KeyError, TypeError, ValueError):
        return False
    # The rectangle is the display's Dock backing surface, not a transient Dock panel.
    if any(abs(a - b) > 1 for a, b in zip(screen, backdrop)):
        return False
    # An auto-hidden Dock has no reserved visible-frame inset, so its possible overlay stays blocked.
    if all(abs(a - b) <= 1 for a, b in zip(screen, visible)):
        return False
    return contains(visible, document)


def window_layout(state, document_numbers=None, display_id=None, require_frontmost=True,
                  allow_document_cohort=False):
    if not state["consoleAvailable"]:
        raise ValueError("Console session unavailable")
    if require_frontmost and not state["frontmost"]:
        raise ValueError("Target must be foreground")
    windows = state["windows"]
    auxiliaries = auxiliary_titlebars(state, document_numbers) if document_numbers else {}
    windows = [w for w in windows if w["number"] not in auxiliaries]
    numbers = [row["number"] for row in windows]
    if not numbers or len(set(numbers)) != len(numbers):
        raise ValueError("Missing or duplicate document window")
    if document_numbers is None:
        if len(numbers) != 1:
            raise ValueError("Expected one target window")
    elif set(document_numbers) != set(numbers):
        raise ValueError("Visible windows differ from the verified documents")
    result = {}
    document_set = set(document_numbers or ())
    for window in windows:
        if len(window["displays"]) != 1:
            raise ValueError("Document window must be on one display")
        display = window["displays"][0]
        if display_id is not None and display["id"] != display_id:
            raise ValueError(f"Target window is on display {display['id']}, expected display {display_id}")
        if display["awake"] is not True or display["containsWindow"] is not True:
            raise ValueError("Window is partly offscreen or display asleep")
        obstructions = [overlap for overlap in window["overlaps"]
                        if not (overlap.get("ownedByTarget") is True
                                and (auxiliaries.get(overlap.get("windowNumber")) == window["number"]
                                     or allow_document_cohort
                                     and overlap.get("windowNumber") in document_set))
                        and not is_safe_dock_backdrop(
                            overlap, window, display, state.get("dockPID"))]
        if obstructions:
            details = "; ".join(
                f"window {overlap.get('windowNumber', 'unknown')} "
                f"layer {overlap.get('layer', 'unknown')} "
                f"owner {overlap.get('ownerName') or overlap.get('ownerPID', 'unknown')} "
                f"alpha {overlap.get('alpha', 'unknown')} "
                f"sharing {overlap.get('sharingState', 'unknown')}"
                for overlap in obstructions
            )
            raise ValueError(f"Document window overlapped at observation time: {details}")
        hz = display.get("currentModeHz")
        if type(hz) not in (float, int) or not math.isfinite(hz) or hz <= 0:
            raise ValueError("Current display refresh rate was not verified")
        origin, size = window["bounds"]
        if (len(origin) != 2 or len(size) != 2 or not all(type(n) in (int, float) and math.isfinite(n)
                                                         for n in [*origin, *size]) or min(size) <= 0):
            raise ValueError("Window bounds are invalid")
        result[window["number"]] = {"id": display["id"], "refreshHz": hz, "bounds": [origin, size]}
    return result


def foreground_document_number(state, document_numbers):
    """Return the front-to-back first requested document reported by WindowServer."""
    requested = set(document_numbers)
    ordered = [window["number"] for window in state["windows"] if window["number"] in requested]
    if len(ordered) != len(requested):
        raise ValueError("Missing a requested document window")
    return ordered[0]
