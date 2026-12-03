"""Compare two ordered screenshot readings without assigning action numbers."""
from collections import Counter


def compare_frames(previous: dict | None, current: dict | None) -> dict:
    if previous is None or current is None:
        return {"status": "unavailable", "removed": [], "added": []}
    before = [item["rank"] for item in previous["hand"]]
    after = [item["rank"] for item in current["hand"]]
    if None in before or None in after:
        return {"status": "unreadable_hand", "removed": [], "added": []}
    removed = list((Counter(before) - Counter(after)).elements())
    added = list((Counter(after) - Counter(before)).elements())
    result = {"status": "unresolved", "removed": removed, "added": added}
    prior_table, table = previous["table"], current["table"]
    if prior_table["status"] == "settlement":
        result["status"] = "round_boundary"
    elif added:
        result["status"] = "hand_growth"
    elif table["status"] != "visible":
        result["status"] = table["status"]
    elif removed and Counter(removed) == Counter(table["cards"]):
        result["status"] = "self_candidate"
    elif removed:
        result["status"] = "gap"
    elif (prior_table["status"] == "visible" and table.get("fingerprint")
          and table["fingerprint"] == prior_table.get("fingerprint")):
        result["status"] = "repeated_candidate"
    return result
