"""Offline interoperability checks for the synthetic Spark Brain v1 example."""
import json
from pathlib import Path


def verify(sample):
    def require(condition, message):
        if not condition:
            raise ValueError(message)

    require(sample["schema"] == 1, "Unknown fixture version")
    wait, restored, edition = (sample[name] for name in ("waiting", "resumed", "edition"))
    for key in ("topic", "task"):
        require(wait[key] == restored[key] == edition[key] and wait[key], key)
    require(wait["phase"] == "review" and len(wait["waiting"]) == 1, "Review")
    require(restored["phase"] == "paused" and restored["resumed"] and not restored["waiting"], "Restore")
    require(restored["needsNewAuthorization"], "Resume requires fresh permission")
    require(wait["latest"] == restored["latest"] == edition["parent"] != edition["id"], "Version link")
    require(edition["state"] == "partial", "Unsigned edition")
    groups = [edition[key] for key in ("direct", "affected", "supported")]
    require(list(map(len, groups)) == [24, 8, 7], "Claim counts")
    require(len(set().union(*groups)) == 39, "Claims must be disjoint")
    require(sample["boundary"] == "口径不同", "Changed scope")
    for name, state in [("allowed", "available"), ("changed", "changed"), ("denied", "denied")]:
        proof = sample[name]
        require(proof["archive"] == edition["archive"] and proof["claim"] in groups[2], "Claim scope")
        require(proof["requiresNewExternalConsent"] is True, "No inherited consent")
        cards = proof["cards"]
        require(cards[0]["access"] == state and len(cards) == 3, "Visibility")
        visible = {card["id"] for card in cards if card["canOpen"]}
        for card in cards:
            require(card["canOpen"] == (card["access"] == "available"), "Action inconsistent")
            if not card["canOpen"]:
                require(not card["sentences"] and "observation" not in card, "Expired identity")
        require(proof["canConfirm"] == (name == "allowed"), "Stale confirmation")
        expected = [[cards[2]["id"]]]
        if name == "allowed":
            expected.insert(0, [cards[0]["id"], cards[1]["id"]])
            require(proof["links"][0]["relation"] == "repeated", "Syndication")
        require(proof["clauses"][0]["alternatives"] == expected, "Do not shrink joint support")
        for link in proof["links"]:
            require({link["left"], link["right"]} <= visible, "Stale relation")


if __name__ == "__main__":
    verify(json.loads(Path(__file__).with_name("brain-v1.json").read_text(encoding="utf-8")))
    print("Spark Brain v1 OK")
