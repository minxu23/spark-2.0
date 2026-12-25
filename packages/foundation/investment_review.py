"""Figures about reviews and committee memos. Mirrors InvestmentReview in SparkCore."""

from . import investment_rules as rules

# What a reader of two versions of a memo wants to know about. The rest is noise there.
COMPARED = ("option", "calculation", "thesis", "condition", "task", "round", "opinion", "observation", "promise", "outlook", "tranche")
WRITTEN = ("title", "request", "amount", "option", "strategy", "worst", "plan", "summary")
DISSENT = ("oppose", "conditional", "undecided")


def reviews(target, now):
    """What everyone may know about each round. Until it opens that is only how many have submitted."""
    found = {}
    for review in target.current("round"):
        opened = target.opened(review, now)
        found[review["id"]] = dict(state="cancelled" if "cancelled" in review["data"] else "open" if opened else "sealed",
                                   submitted=len(target.submitted(review)), total=len(review["data"]["reviewers"]),
                                   **(dict(tally=tally(target, review)) if opened else {}))
    return found


def tally(target, review):
    """One model in several roles counts once, and passages from one publication are one source. What a model said after
    the round had opened doesn't count."""
    opinions = [item for item in target.current("opinion") if item["data"]["round"] == review["id"]
                and "to" not in item["data"] and item["data"]["state"] == "submitted"]
    challenged = [item for item in opinions if item["data"]["role"] == rules.CHALLENGER]
    late = sorted(item["id"] for item in opinions if "model" in item["data"] and not target.waiting(review, item))
    heard = [item for item in opinions if item["id"] not in late]
    # Being asked to object is no vote against.
    opinions = [item for item in heard if item not in challenged]
    asked = sum(item["role"] == rules.CHALLENGER for item in review["data"]["reviewers"])
    models = lambda items: len({model_name(item["data"]["model"]) for item in items if "model" in item["data"]})
    stances = {}
    for stance in ("support", "conditional", "oppose", "undecided"):
        here = [item for item in opinions if item["data"]["stance"] == stance]
        stances[stance] = [sum("model" not in item["data"] for item in here), models(here)]
    cited, passages = {}, []
    for item in heard:
        for index, point in enumerate(item["data"]["points"]):
            cited.update({key: target.cited_as(key, item["seq"]) for key in point.get("evidence", ())})
            if "material" in point:
                passages.append(dict(id=f"{item['id']}.{index}", data=dict(material=point["material"])))
    evidence = [item for _, item in sorted(cited.items()) if item] + passages
    return dict(people=sum("model" not in item["data"] for item in opinions), models=models(opinions),
                stances=stances, evidence=len(evidence), sources=len(target.sources(evidence)), late=late,
                **(dict(challenged=[len(challenged), asked]) if asked else {}))


def model_name(value):
    """One model reached through two services is still one model."""
    return value.rpartition("/")[2].strip().lower().replace(".", "-")


def compiled(target, memo):
    """The parts of a memo that come from records, in the versions of the moment it was submitted."""
    pointed = lambda kind: target.pointed(memo, kind)
    keys = lambda items: [[item["type"], item["id"], item["rev"]] for item in items]
    opinions, rounds = pointed("opinion"), pointed("round")
    # Support that somebody contradicted afterwards is disputed as well.
    disputed = {item["data"]["to"] for item in opinions if item["data"].get("reply") in ("partly", "reject")}
    dissent = [item for item in opinions if "to" not in item["data"] and (
        item["data"]["role"] == rules.CHALLENGER or item["data"]["stance"] in DISSENT or item["id"] in disputed or any(point["kind"] == "question" for point in item["data"]["points"]))]
    heard = {item["id"] for item in dissent}
    return dict(
        options=keys(pointed("option")), outlooks=keys(pointed("outlook")), valuations=keys(pointed("calculation")),
        assumptions=keys(item for item in pointed("thesis") if item["data"]["status"] != "retired"),
        prerequisites=keys(item for item in pointed("condition") if item["data"]["purpose"] == "prerequisite" or item["data"].get("blocking")),
        tranches=keys(item for item in pointed("tranche") if item["data"]["status"] != "cancelled"),
        gaps=keys(item for item in pointed("task") if item["data"]["state"] == "open"),
        # Nobody can leave these out, whatever the summary says.
        dissent=keys(dissent), replies=keys(item for item in opinions if item["data"].get("to") in heard),
        waiting=[item["id"] for item in rounds if "cancelled" not in item["data"] and target.waiting(item, memo)],
        # What was submitted in these stays closed, but that it was submitted is told.
        cancelled=[item["id"] for item in rounds if "cancelled" in item["data"]], changes=changes(target, memo))


def changes(target, memo):
    earlier = [item for item in target.current("memo") if item["seq"] < memo["seq"]]
    if not earlier:
        return None
    last = max(earlier, key=lambda item: item["seq"])
    records = lambda item: {(kind, key): rev for kind, key, rev in item["data"]["snapshot"]["records"] if kind in COMPARED}
    # A material this person may not see isn't mentioned, not even by its id.
    materials = lambda item: {key for key, _ in item["data"]["snapshot"]["materials"] if key in target.materials}
    before, after = records(last), records(memo)
    return dict(previous=last["id"], fields=[key for key in WRITTEN if last["data"].get(key) != memo["data"].get(key)],
                records=[[*key, before.get(key, 0), after.get(key, 0)] for key in sorted({*before, *after}) if before.get(key) != after.get(key)],
                added=sorted(materials(memo) - materials(last)), removed=sorted(materials(last) - materials(memo)))
