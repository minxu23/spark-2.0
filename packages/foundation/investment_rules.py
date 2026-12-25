"""Rules for research projects. Mirrors InvestmentProject, InvestmentRules and InvestmentSchema in SparkCore.

contracts/schemas/investment holds the samples that both implementations must pass.
"""
from collections import defaultdict
from datetime import datetime
from decimal import Decimal
import copy
import hashlib
import json
from pathlib import Path
import re
from zoneinfo import ZoneInfo

from . import investment_analysis as analysis
from .reading import has_text, normalized, _EDGE
from .workspace import Problem

MAX_CHANGES = 20
MAX_RECORD = 64 * 1024
MAX_MATERIALS = 200
MAX_RECORDS = 5000
MAX_TEXT = 2 * 1024 * 1024
# What stays readable of a withdrawn text: one passage, and all of them together.
MAX_PASSAGE = 2000
MAX_PASSAGES = 20_000
MAX_TEXTS = 64 * 1024 * 1024
SEPARATOR = "\x1e"
PERIODS = {"year": 1, "half": 2, "quarter": 4, "month": 12}
VALUE_FIELDS = ("metric", "period", "kind", "value", "missing", "confirmed", "scope", "span")

_TABLE = json.loads((Path(__file__).resolve().parents[2] / "contracts/schemas/investment/records.json").read_text("utf-8"))
RECORD_TYPES = frozenset(_TABLE["types"])
# Added by the program when a record is stored. A client can't send them.
STAMPED = ("snapshot", "result")
FINAL = ("decision", "preview", "memo")
# What a diary of a competition project ends in. The other actions are trades.
RESPONSES = ("track", "adjust", "respond")
# The terms of these sites forbid use with a model. The same list is in contracts/schemas/investment/sources.json.
CLOSED_HOSTS = ("hkexnews.hk", "hkex.com.hk")
# Money of a proposal by how certain it is. What was cancelled counts nowhere.
FUNDED = ("planned", "reserved", "committed", "paid")
PAID_FIELDS = ("amount", "currency", "status", "paidOn")
# A reviewer who was asked to argue against the proposal. Counted apart from the others.
CHALLENGER = "challenger"
STEP_PLAN = ("key", "question", "kind", "materials", "query", "round")
MOVES = {"draft": ("draft", "approved"), "approved": ("approved", "running", "stopped"),
         "running": ("running", "paused", "completed", "stopped"), "paused": ("paused", "running", "stopped"),
         "completed": ("completed",), "stopped": ("stopped",)}


class Refused(Problem):
    """A refusal that names the field or the records that caused it."""

    def __init__(self, code, reason, field="", records=()):
        super().__init__(code, reason)
        self.field, self.records = field, list(records)


def bad(field):
    return Refused(400, "invalid_request", field)


def need(ok, field):
    if not ok:
        raise bad(field)


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


# Schema

def is_id(text):
    return isinstance(text, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", text) is not None


def is_date(text):
    if not isinstance(text, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", text):
        return False
    try:
        datetime.strptime(text, "%Y-%m-%d")
    except ValueError:
        return False
    return True


def decimal(text):
    if isinstance(text, str) and re.fullmatch(r"-?(?:0|[1-9][0-9]{0,23})(?:\.[0-9]{1,12})?", text):
        return Decimal(text)
    return None


def is_zone(text):
    if not isinstance(text, str) or not (text == "UTC" or "/" in text):
        return False
    try:
        ZoneInfo(text)
    except (OSError, ValueError, KeyError):  # An unknown name is a KeyError.
        return False
    return True


class References:
    def __init__(self):
        self.records, self.materials, self.members = [], [], []


def _check_object(data, spec, path, found):
    need(type(data) is dict, path)
    for key in sorted(data):
        need(key in spec, path + key)
    for key, rule in sorted(spec.items()):
        optional = rule.endswith("?")
        if key not in data:
            need(optional, path + key)
        else:
            _check(data[key], rule.removesuffix("?"), path + key, found)


def _check(value, rule, path, found):
    kind, *rest = rule.split(":")
    if kind in ("text", "line"):
        ok = (isinstance(value, str) and has_text(value) and len(value) <= int(rest[0]) and "\0" not in value
              and not re.search("[\ud800-\udfff]", value) and (kind == "text" or not re.search(r"[\r\n]", value)))
    elif kind == "enum":
        ok = isinstance(value, str) and value in rest[0].split("|")
    elif kind == "date":
        ok = is_date(value)
    elif kind == "decimal":
        ok = decimal(value) is not None
    elif kind == "int":
        ok = type(value) is int and int(rest[0]) <= value <= int(rest[1])
    elif kind == "bool":
        ok = type(value) is bool
    elif kind == "zone":
        ok = is_zone(value)
    elif kind == "id":
        ok = is_id(value)
    elif kind in ("member", "material", "ref"):
        ok = isinstance(value, str) and 0 < len(value) <= 128 and value.isprintable()
        need(ok, path)
        if kind == "ref":
            found.records.append(rest[0] + ":" + value)
        else:
            (found.members if kind == "member" else found.materials).append(value)
    elif kind in ("refs", "materials"):
        ok = (type(value) is list and len(value) <= 200 and all(isinstance(item, str) for item in value)
              and len(set(value)) == len(value))
        need(ok, path)
        if kind == "refs":
            found.records += [rest[0] + ":" + item for item in value]
        else:
            found.materials += value
    elif kind == "object":
        _check_object(value, _TABLE["objects"][rest[0]], path + ".", found)
        _relations(rest[0], value, path + ".")
        if rest[0] == "target":
            found.records.append(value["type"] + ":" + value["id"])
        ok = True
    elif kind == "objects":
        need(type(value) is list and len(value) <= int(rest[1]), path)
        for item in value:
            _check_object(item, _TABLE["objects"][rest[0]], path + ".", found)
            _relations(rest[0], item, path + ".")
        ok = True
    elif kind == "decimals":
        ok = type(value) is list and 0 < len(value) <= int(rest[0]) and all(decimal(item) is not None for item in value)
    elif kind == "lines":
        need(type(value) is list and len(value) <= int(rest[0]), path)
        for item in value:
            _check(item, "line:" + rest[1], path, found)
        ok = True
    else:
        ok = False
    need(ok, path)


def _relations(kind, data, path=""):
    if kind == "period":
        need(data["n"] <= PERIODS[data["type"]], path + "n")
    elif kind == "position":
        kinds = [key for key in ("section", "page", "ms") if key in data]
        need(len(kinds) == 1 or kinds == ["section", "ms"], path + "section")
        need(("section" in data) == ("paragraph" in data), path + "paragraph")
        if "through" in data:
            need("paragraph" in data and data["through"] >= data["paragraph"], path + "through")
        need(("start" in data) == ("end" in data), path + "end")
        if "start" in data:
            need(data["start"] < data["end"] and "through" not in data, path + "end")
    elif kind == "condition":
        rule = set(data.get("rule", {}))
        if data["kind"] == "metric":
            need(rule == {"metric", "op", "threshold", "periods", "period"}, path + "rule")
        elif data["kind"] == "count":
            need(rule in ({"needed"}, {"needed", "unit"}), path + "rule")
        else:
            need("rule" not in data, path + "rule")
        if data.get("met"):
            need("metReason" in data, path + "metReason")
    elif kind == "observation":
        need(("value" in data) != ("missing" in data), path + "value")
        need((data["kind"] == "scenario") == ("scenario" in data), path + "scenario")
    elif kind == "task":
        need(data["state"] == "open" or "closing" in data, path + "closing")
    elif kind == "decision":
        need((data["kind"] == "diary") == ("action" in data), path + "action")
        need((data["kind"] == "resolution") == ("conclusion" in data), path + "conclusion")
        need((data["kind"] in ("correction", "outcome")) == ("about" in data), path + "about")
        need(data["kind"] == "outcome" or "cause" not in data, path + "cause")
        need(data["kind"] == "outcome" or "lesson" not in data, path + "lesson")
        need(data["kind"] == "resolution" or "memo" not in data, path + "memo")
        if data.get("conclusion") == "diligence":
            need(data.get("tasks"), path + "tasks")
        for key in ("proposer", "owner", "renews"):
            need(data["kind"] == "resolution" or key not in data, path + key)
        # Whoever renews a decision says what they would do without the earlier one.
        need(("renews" in data) == ("afresh" in data), path + "afresh")
        for key in ("stands", "process"):
            need(data["kind"] == "outcome" or key not in data, path + key)
    elif kind == "tranche":
        # Small enough that every client adds it up exactly.
        amount = decimal(data["amount"])
        need(0 < amount < 10 ** 15 and amount.as_tuple().exponent >= -4, path + "amount")
        need(re.fullmatch("[A-Z]{3}", data["currency"]), path + "currency")
        need((data["status"] == "paid") == ("paidOn" in data), path + "paidOn")
        need(data["status"] == "paid" or "override" not in data, path + "override")
    elif kind == "expectation":
        need("low" not in data or "high" not in data or decimal(data["low"]) <= decimal(data["high"]), path + "high")
    elif kind == "preview":
        metrics = [item["metric"] for item in data["items"]]
        need(metrics and len(set(metrics)) == len(metrics), path + "items")
    elif kind == "input":
        _input(data, path)
    elif kind == "calculation":
        _calculation(data, path)
    elif kind == "peer":
        need(decimal(data["multiple"]) > 0, path + "multiple")
    elif kind == "limits":
        need(decimal(data["cost"]) >= 0, path + "cost")
    elif kind == "step":
        need((data["kind"] == "materials") == bool(data.get("materials")), path + "materials")
        need((data["kind"] == "materials") == ("query" not in data), path + "query")
        need("query" not in data or is_query(data["kind"], data["query"]), path + "query")
    elif kind == "investigation":
        keys = [item["key"] for item in data["steps"]]
        need(len(set(keys)) == len(keys) and (keys or data["state"] == "draft"), path + "steps")
        need(decimal(data["cost"]) >= 0, path + "cost")
        need(all(item["round"] <= data["limits"]["rounds"] for item in data["steps"]), path + "steps")
    elif kind == "finding":
        need(("material" in data) == ("position" in data), path + "position")
        # A stated fact without a passage behind it is only a claim.
        need(data["kind"] not in ("fact", "counter") or "material" in data, path + "material")
    elif kind == "round":
        members = [item["member"] for item in data["reviewers"]]
        need(members and len(set(members)) == len(members), path + "reviewers")
        # Somebody has to say what they think themselves.
        need(any(item["role"] != CHALLENGER for item in data["reviewers"]), path + "reviewers")
    elif kind == "point":
        need(("material" in data) == ("position" in data), path + "position")
    elif kind == "opinion":
        _opinion(data, path)


def _opinion(data, path):
    reply, model, challenger = "to" in data, "model" in data, data.get("role") == CHALLENGER
    need(reply == ("point" in data), path + "point")
    need(reply == ("reply" in data), path + "reply")
    need(reply != ("role" in data), path + "role")
    need(not (reply and "stance" in data), path + "stance")
    need(not reply or data["state"] == "submitted", path + "state")
    # Only a model quotes materials directly. People cite evidence, which others can check and dispute.
    need(not (model and reply), path + "model")
    need(model == bool(data.get("materials")), path + "materials")
    need(model or "cost" not in data, path + "cost")
    # Objections somebody was asked to look for aren't their own conclusion, and a model needs no such duty.
    need(not (challenger and model), path + "role")
    need(not (challenger and "stance" in data), path + "stance")
    need(all(item.get("material") in data.get("materials", ()) for item in data["points"] if "material" in item), path + "points")
    need(not model or data["state"] == "submitted", path + "state")
    if reply:
        need(len(data["points"]) == 1 and data["points"][0].get("evidence"), path + "points")
    elif data["state"] == "submitted":
        need(challenger or "stance" in data, path + "stance")
        need(data["points"], path + "points")


def is_query(kind, text):
    """Only public addresses of the one connected source. The part after # names the kind of report and isn't sent."""
    pattern = {"facts": r"api/xbrl/companyconcept/CIK[0-9]{10}/[a-z-]{2,20}/[A-Za-z0-9]{1,200}\.json",
               "filing": r"submissions/CIK[0-9]{10}\.json#[0-9A-Z-]{1,10}"}[kind]
    return re.fullmatch(r"https://data\.sec\.gov/" + pattern, text) is not None


def _input(data, path):
    key = data["key"]
    flow = analysis.flow_number(key) is not None
    need(flow or key in ("rate", "growth", "base", "debt", "shares", "multiple", "scale"), path + "key")
    need(not ("value" in data and "observation" in data), path + "value")
    need("observation" not in data or flow or key in ("base", "debt", "shares"), path + "observation")
    if "value" in data:
        need(_in_range(key, decimal(data["value"])), path + "value")


def _in_range(key, value):
    # Outside these the discount factors stop being meaningful.
    return (-90 <= value <= 1000 if key in ("rate", "growth") else 0 <= value <= 1000 if key == "scale"
            else value > 0 if key == "multiple" else True)


def _calculation(data, path):
    method = data["method"]
    allowed = {"cashflow": ("rate", "scale"), "dcf": ("rate", "scale", "debt", "shares"), "multiple": ("base", "debt", "shares")}[method]
    allowed += {"growth": ("growth",), "multiple": ("base", "multiple")}.get(data.get("terminal"), ())
    first = 1 if method == "dcf" else 0

    def fits(key):
        number = analysis.flow_number(key)
        return key in allowed or number is not None and method != "multiple" and number >= first

    need(method == "dcf" or "terminal" not in data, path + "terminal")
    need((method == "multiple") == ("basis" in data), path + "basis")
    need((method == "multiple") == bool(data.get("peers")), path + "peers")
    groups = [(data["inputs"], "inputs")] + [(item["changes"], "scenarios") for item in data.get("scenarios", [])]
    for items, name in groups:
        keys = [item["key"] for item in items]
        need(len(set(keys)) == len(keys) and all(map(fits, keys)), path + name)
        # A scenario states what it changes. Leaving a value out there would hide the change.
        need(name == "inputs" or keys and all("value" in item or "observation" in item for item in items), path + name)
    names = [item["name"] for item in data.get("scenarios", [])]
    need(len(set(names)) == len(names) and "基准" not in names, path + "scenarios")
    if "sensitivity" in data:
        table = data["sensitivity"]
        # Varying what the valuation doesn't use would fill a table with one number.
        given = {item["key"] for item in data["inputs"] if "value" in item or "observation" in item} | {"scale"}
        need(method != "multiple" and table["row"] != table["column"], path + "sensitivity")
        for axis, values in (("row", "rows"), ("column", "columns")):
            need(fits(table[axis]) and table[axis] in given and all(_in_range(table[axis], decimal(value)) for value in table[values]), path + "sensitivity")


def valid_project(data):
    _check_object(data, _TABLE["project"], "", References())
    known = subject_ids(data)
    need(len(set(known)) == len(known), "subjects.id")


def subject_ids(data):
    """Metrics and outlooks name a subject by this, so a new name loses nothing. Older projects have none yet."""
    return [item["id"] for item in data.get("subjects", ()) if "id" in item]


def subject_names(data):
    return {item["id"]: item["name"] for item in data.get("subjects", ()) if "id" in item}


def validate(kind, data):
    need(kind in RECORD_TYPES, "type")
    found = References()
    _check_object(data, _TABLE["types"][kind], "", found)
    _relations(kind, data)
    return found


# Texts and time

def clean(text):
    return normalized(text).replace(SEPARATOR, "").replace("\0", "")


def freeze(body, summary=""):
    body, summary = clean(body), clean(summary)
    return body + SEPARATOR + summary if summary else body


def paragraphs(frozen, section):
    body, _, summary = frozen.partition(SEPARATOR)
    return [item for item in re.split(r"\n[ \t]*\n+", summary if section == "summary" else body) if has_text(item)]


def quote(frozen, position):
    """Returns None outside the text. A similar passage is never used instead."""
    if "page" in position:
        pages = frozen.partition(SEPARATOR)[0].split("\f")
        if position["page"] > len(pages):
            return None
        text = pages[position["page"] - 1]
    elif "paragraph" in position:
        blocks = paragraphs(frozen, position.get("section"))
        first, last = position["paragraph"], position.get("through")
        if first >= len(blocks) or last is not None and not first <= last < len(blocks):
            return None
        if last is not None:
            return "\n\n".join(blocks[first:last + 1])
        text = blocks[first]
    elif "ms" in position:
        return frozen.partition(SEPARATOR)[0]
    else:
        return None
    if "start" in position:
        if position["end"] > len(text):
            return None
        text = text[position["start"]:position["end"]]
    return text


def passage(frozen, position):
    """The whole paragraph or page around a quote, for reading once the text is gone. A long one is cut around the quote.
    A place in a recording has no such passage."""
    if "page" not in position and "paragraph" not in position:
        return None
    text = quote(frozen, {key: value for key, value in position.items() if key not in ("start", "end")})
    if text is None or len(text) <= MAX_PASSAGE:
        return text
    start, end = position.get("start", 0), position.get("end", 0)
    first = max(0, min(start - max(0, MAX_PASSAGE - (end - start)) // 2, len(text) - MAX_PASSAGE))
    return ("…" if first else "") + text[first:first + MAX_PASSAGE] + ("…" if first + MAX_PASSAGE < len(text) else "")


def day(moment, zone):
    return datetime.fromtimestamp(moment, ZoneInfo(zone)).strftime("%Y-%m-%d")


def period_index(value):
    if type(value) is not dict or value.get("type") not in PERIODS:
        return None
    return value["type"], value["year"] * PERIODS[value["type"]] + value["n"] - 1


def period_key(kind, index):
    year, number = divmod(index, PERIODS[kind])
    return {"half": f"{year}H{number + 1}", "quarter": f"{year}Q{number + 1}",
            "month": f"{year}-{number + 1:02d}"}.get(kind, str(year))


def canonical_link(raw):
    """Drops what varies between copies of one link: scheme, case of the host, fragment and tracking tags."""
    scheme, mark, rest = raw.strip(_EDGE).partition("://")
    if not mark or scheme.lower() not in ("http", "https"):
        return ""
    address, _, query = rest.partition("#")[0].partition("?")
    host, slash, path = address.partition("/")
    query = "&".join(item for item in query.split("&") if item and not item.lower().startswith("utm_"))
    if not host:
        return ""
    return host.lower() + (slash + path).rstrip("/") + ("?" + query if query else "")


def closed(origin):
    """True for a source whose terms don't allow giving its text to a model."""
    import unicodedata
    # Browsers accept many spellings of one address. A link typed without its scheme counts too.
    text = unicodedata.normalize("NFKC", origin).strip().replace("\\", "/")
    host = re.split(r"[/?#]", re.sub(r"^[A-Za-z][A-Za-z0-9+.-]*:/*|^/+", "", text) if "/" in text else text, maxsplit=1)[0]
    host = host.rpartition("@")[2].partition(":")[0].rstrip(".").lower()
    return any(host == name or host.endswith("." + name) for name in CLOSED_HOSTS)


def spoken(words, text):
    """The confidential words that a text contains, whatever their case, width or spacing."""
    import unicodedata

    def plain(value):
        value = unicodedata.normalize("NFKC", value).lower().replace("ß", "ss").replace("ς", "σ")
        return "".join(char for char in value if not char.isspace() and char not in "\u200b\u200c\u200d\u2060\ufeff")
    return [word for word in words if plain(word) in plain(text)]


# Project

class Project:
    """All versions of one project. Materials are plain dicts with id, digest, resource, origin, withdrawn and model."""

    def __init__(self, kind, lead, state="active", zone="UTC", seq=0, external=False, secrets=(), named=None):
        self.kind, self.lead, self.state, self.zone, self.seq = kind, lead, state, zone, seq
        # Whether an investigation may ask outside sources, and the words no such question may contain.
        self.external, self.secrets = external, tuple(secrets)
        # The names of the subjects that a record may point at, by number.
        self.named = dict(named or {})
        self.history, self.materials, self.latest = defaultdict(list), {}, defaultdict(dict)
        # What each report text was made from, by any version of its record.
        self.cited = defaultdict(set)
        # The evidence each figure and promise was ever linked to.
        self.backed = defaultdict(set)
        # Figures and promises that this view must not show, and the project it is a view of.
        self.veiled, self.whole, self.known = frozenset(), None, {}

    def fork(self):
        other = copy.copy(self)
        other.history = defaultdict(list, {key: list(value) for key, value in self.history.items()})
        other.latest = defaultdict(dict, {key: dict(value) for key, value in self.latest.items()})
        other.materials = dict(self.materials)
        other.cited = defaultdict(set, {key: set(value) for key, value in self.cited.items()})
        other.backed = defaultdict(set, {key: set(value) for key, value in self.backed.items()})
        other.known = {}
        return other

    def add(self, record):
        """Versions arrive in order."""
        self.history[record["type"], record["id"]].append(record)
        self.latest[record["type"]][record["id"]] = record
        if record["type"] == "report" and record["data"] and "material" in record["data"]:
            self.cited[record["data"]["material"]].update(record["data"]["materials"])
        if record["type"] == "link" and record["data"] and record["data"]["target"]["type"] in ("observation", "promise"):
            self.backed[record["data"]["target"]["type"], record["data"]["target"]["id"]].add(record["data"]["evidence"])
        self.seq = max(self.seq, record["seq"])

    def versions(self, kind, key):
        return self.history.get((kind, key), [])

    def record(self, kind, key):
        found = self.latest[kind].get(key)
        return found if found and found["data"] is not None else None

    def locked_figures(self):
        """Also deleted ones, whose earlier versions stay in the history."""
        return [key for key, item in self.latest["observation"].items() if self.locked(item)]

    def current(self, kind):
        """Current records of a type, oldest first. Insertion order follows the first version."""
        return [item for item in self.latest[kind].values() if item["data"] is not None]

    def everything(self):
        return [item for kind in self.latest for item in self.current(kind)]

    # Evidence

    def evidence(self, kind, key):
        found = []
        for link in self.current("link"):
            if link["data"]["target"] == {"type": kind, "id": key}:
                item = self.record("evidence", link["data"]["evidence"])
                if item:
                    found.append((link, item))
        return found

    def available(self, material):
        return material in self.materials and not self.materials[material]["withdrawn"]

    def origins(self, material):
        """The material, and for a report everything it was made from, through other reports too.

        Every version of a report record counts, also a deleted one. Otherwise editing the record would free the text."""
        found, waiting = set(), [material]
        while waiting:
            key = waiting.pop()
            if key not in found:
                found.add(key)
                waiting += self.cited.get(key, ())
        return found

    def readable(self, material):
        """False when withdrawn, or for a report made from something withdrawn."""
        return all(map(self.available, self.origins(material)))

    def locked(self, observation):
        """A figure that rests on a material this viewer may not see. Withdrawing a material leaves its figures:
        only its text goes, and the source stays named."""
        return ("observation", observation["id"]) in self.veiled

    def excerpts(self, material, frozen):
        """What current evidence quotes from a material, by evidence. The rest of the text is not kept.
        Nothing of a report that can no longer be opened because of what it was made from."""
        found, room = {}, MAX_PASSAGES
        if not self.readable(material):
            return found
        for item in self.current("evidence"):
            if item["data"]["material"] == material:
                text = passage(frozen, item["data"]["position"])
                if text and len(text) <= room:
                    found[item["id"]] = text
                    room -= len(text)
        return found

    def unsourced(self):
        """Current figures that have evidence, none of which can be opened any more."""
        found = set()
        for item in self.current("observation"):
            evidence = self.evidence("observation", item["id"])
            if evidence and not any(self.readable(proof["data"]["material"]) for _, proof in evidence):
                found.add(item["id"])
        return found

    def unseen(self, viewer):
        """Figures and promises that rest on a material this person may not see. Linking a source of their own doesn't
        show them one: that takes someone who can see what is hidden, or a link that was there before it."""
        whole = self.whole or self
        if viewer == whole.lead or not any(item.get("viewers") for item in whole.materials.values()):
            return frozenset()
        if (viewer, whole.seq) not in whole.known:
            hidden = {key for key in whole.materials if not whole.allowed(key, viewer)}
            whole.known[viewer, whole.seq] = frozenset(
                name for name, evidence in whole.backed.items() if whole._rests(name, evidence, hidden))
        return whole.known[viewer, whole.seq]

    def _rests(self, name, evidence, hidden):
        """True when a figure or promise was ever linked to one of these materials, and nobody entitled gave it another source."""
        involved, since = set(), []
        for key in evidence:
            found = [item for item in self.versions("evidence", key) if item["data"] and item["data"]["material"] in hidden]
            if found:
                involved.update(item["data"]["material"] for item in found)
                since.append(max(found[0]["seq"], next(
                    item["seq"] for (kind, _), versions in self.history.items() if kind == "link" for item in versions
                    if item["data"] and item["data"]["evidence"] == key and item["data"]["target"] == dict(type=name[0], id=name[1]))))
        if not since:
            return False
        content = self.last_seq(*name, VALUE_FIELDS if name[0] == "observation" else ("statement",))
        for link, item in self.evidence(*name):
            if item["data"]["material"] in hidden or not self.readable(item["data"]["material"]):
                continue
            sources = [self._changed("link", link["id"], ("evidence", "target")), self._changed("evidence", item["id"], ("material", "position"))]
            if (max(content, *(source["seq"] for source in sources)) < min(since)
                    or all(self.allowed(key, source["author"]) for source in sources for key in involved)):
                return False
        return True

    def hidden(self, finding):
        """True when any version of a finding rests on something withdrawn. Calling it an inference later doesn't free it."""
        return any(not self.readable(material) for item in self.versions("finding", finding["id"]) if item["data"]
                   for material in {item["data"].get("material"), *item["data"].get("materials", ())} - {None})

    def muted(self, opinion):
        """True for an opinion of a model that was made from something withdrawn. What people wrote stays."""
        return any(not self.readable(key) for key in opinion["data"].get("materials", ()))

    def subjects(self, condition, until=None):
        """What counts for a condition. With `until`, only what was already so at that point in the project."""
        import unicodedata
        found = set()
        for link, item in self.evidence("condition", condition["id"]):
            if until is not None and max(self.last_seq("link", link["id"], ("evidence", "target", "relation")), self.last_seq(
                    "evidence", item["id"], ("material", "position", "subject", "verdict"))) > until:
                continue
            if (link["data"]["relation"] == "supports" and item["data"].get("verdict") == "valid"
                    and self.readable(item["data"]["material"])):
                found.add(unicodedata.normalize("NFC", item["data"].get("subject", "").strip(_EDGE)).lower())
        return sorted(found - {""})

    def sources(self, evidence):
        """Groups evidence that goes back to the same publication. A group chosen by hand adds to the automatic ones."""
        parent = list(range(len(evidence)))

        def root(index):
            while parent[index] != index:
                index = parent[index]
            return index

        owners = {}
        for index, item in enumerate(evidence):
            for key in self._source_keys(item):
                if key in owners:
                    parent[root(index)] = root(owners[key])
                else:
                    owners[key] = index
        groups = {}
        for index, item in enumerate(evidence):
            groups.setdefault(root(index), []).append(item)
        return list(groups.values())

    def _source_keys(self, item):
        keys = ["origin:" + item["data"]["origin"]] if "origin" in item["data"] else []
        material = self.materials.get(item["data"]["material"])
        if not material:
            return keys or ["evidence:" + item["id"]]
        keys.append("digest:" + material["digest"])
        if material["resource"]:
            keys.append("resource:" + material["resource"])
        link = canonical_link(material["origin"])
        return keys + (["link:" + link] if link else [])

    # Conditions

    def actual(self):
        """Confirmed results by metric, length and number of the period."""
        found = defaultdict(lambda: defaultdict(list))
        for item in self.current("observation"):
            data = item["data"]
            if data["kind"] == "actual" and data["confirmed"]:
                kind, index = period_index(data["period"])
                found[data["metric"], kind][index].append(item)
        return found

    def evaluate(self, condition, actual=None):
        """`actual` saves reading every figure again for each of many conditions."""
        rule = condition["data"].get("rule")
        if rule is None:
            return "manual", [], []
        if condition["data"]["kind"] == "count":
            subjects = self.subjects(condition)
            return ("ready" if len(subjects) >= rule["needed"] else "counting"), [], subjects
        metric = self.record("metric", rule["metric"])
        if not metric:
            return "empty", [], []
        rows = (self.actual() if actual is None else actual).get((rule["metric"], rule["period"]))
        if not rows:
            return "empty", [], []
        # Otherwise trying thresholds one after another would tell the figure to someone who may not see it.
        author = self._changed("condition", condition["id"], ("kind", "rule"))["author"]
        unseen = {key for kind, key in self.unseen(author) | self.veiled if kind == "observation"}
        cursor, window = max(rows), []
        for index in range(cursor - rule["periods"] + 1, cursor + 1):
            here = rows.get(index, [])
            match = next((item for item in here if all(
                item["data"].get(key, metric["data"][key]) == metric["data"][key] for key in ("scope", "span"))), None)
            window.append(self._cell(period_key(rule["period"], index), match, here, rule, unseen))
        states = [cell["state"] for cell in window]
        outcome = "untriggered" if "fails" in states else "triggered" if set(states) == {"meets"} else "unverified"
        return outcome, window, []

    def _cell(self, period, match, others, rule, unseen):
        item = match or (others[0] if others else None)
        if item is None:
            return dict(period=period, state="unrecorded", observation="", revision=0, rev=0, value=None)
        data = item["data"]
        if match is None:
            state = "basis"
        elif item["id"] in unseen:
            state = "restricted"
        elif self.locked(item):
            state = "withdrawn"
        elif "missing" in data:
            state = data["missing"]
        else:
            value, limit = decimal(data["value"]), decimal(rule["threshold"])
            state = "meets" if {"lt": value < limit, "le": value <= limit, "gt": value > limit,
                                "ge": value >= limit}[rule["op"]] else "fails"
        return dict(period=period, state=state, observation=item["id"], rev=item["rev"],
                    revision=self.last_change("observation", item["id"], VALUE_FIELDS),
                    value=None if state in ("withdrawn", "restricted") or item["id"] in unseen else data.get("value"))

    def last_change(self, kind, key, fields):
        """The version in which any of these fields last changed. Editing a note is not a new figure."""
        return self._changed(kind, key, fields)["rev"]

    def _changed(self, kind, key, fields):
        versions = self.versions(kind, key)
        last = versions[-1]
        for older in reversed(versions[:-1]):
            if any((older["data"] or {}).get(field) != (last["data"] or {}).get(field) for field in fields):
                break
            last = older
        return last

    def last_seq(self, kind, key, fields):
        return self._changed(kind, key, fields)["seq"]

    def fulfilled(self, condition):
        """Confirmed by the person responsible, and for a count still backed by enough of the evidence that was confirmed.
        Later evidence doesn't replace what was lost. The person confirms again."""
        data = condition["data"]
        if not data.get("met") or data["kind"] != "count":
            return bool(data.get("met"))
        confirmed = self.last_seq("condition", condition["id"], ("met", "metReason", "kind", "rule"))
        return len(self.subjects(condition, confirmed)) >= data["rule"]["needed"]

    # Writing

    def stage(self, changes, author, members, now, text):
        """Checks one write and returns the records to store. Leaves the project itself unchanged."""
        if self.state != "active":
            raise Refused(409, "archived")
        need(type(changes) is list and 1 <= len(changes) <= MAX_CHANGES, "changes")
        for change in changes:
            need(type(change) is dict and set(change) == {"type", "id", "base", "data"}, "changes")
            need(isinstance(change["type"], str) and change["type"] in RECORD_TYPES, "type")
            if change["type"] == "signal":
                raise Refused(400, "system_only")
            need(is_id(change["id"]) and type(change["base"]) is int and change["base"] >= 0, "id")
            if change["type"] in FINAL and self.versions(change["type"], change["id"]):
                raise Refused(409, "append_only", records=[_key(change)])
        need(len(set(map(_key, changes))) == len(changes), "changes")
        stale = [_key(change) for change in changes if change["base"] != self._rev(change["type"], change["id"])]
        if stale:
            raise Refused(409, "revision_conflict", records=stale)
        after, staged, references = self.fork(), [], []
        for change in changes:
            if change["data"] is None:
                need(self.record(change["type"], change["id"]), "data")
            else:
                if len(compact(change["data"]).encode("utf-8", "replace")) > MAX_RECORD:
                    raise Refused(413, "project_limit")
                found = validate(change["type"], change["data"])
                if change["type"] == "round" and change["base"]:
                    # Only cancelling is possible later, also after a reviewer has left.
                    found.members = []
                references.append((found, self._kept(change)))
            record = dict(type=change["type"], id=change["id"], rev=change["base"] + 1, at=now, author=author,
                          seq=after.seq + 1, data=change["data"])
            after.add(record)
            staged.append(record)
        for found, kept in references:
            after._verify_references(found, members, kept)
        for record in staged:
            after._verify(record, self.record(record["type"], record["id"]), author, text)
        if len(after.everything()) > MAX_RECORDS:
            raise Refused(413, "project_limit")
        for record in staged:
            if record["type"] == "calculation" and record["data"]:
                record["data"] = dict(record["data"], result=after.calculate(record["data"]))
            if record["type"] in FINAL:
                # `after` holds the same dict, so the stored version carries its snapshot everywhere.
                record["data"] = dict(record["data"], snapshot=after.snapshot(_key(record), now))
        staged += after._settle(staged, now)
        return staged + after.refresh_signals(now)

    def _rev(self, kind, key):
        versions = self.versions(kind, key)
        return versions[-1]["rev"] if versions else 0

    def _kept(self, change):
        """Materials an investigation or a round already used. Withdrawing one must not keep it from being stopped."""
        old = self.record(change["type"], change["id"]) if change["type"] in ("investigation", "finding", "round") else None
        if old and old["data"].get("state") == "draft" and change["data"].get("state") == "approved":
            return set()
        return set(validate(change["type"], old["data"]).materials) if old else set()

    def _verify_references(self, found, members, kept=()):
        for reference in found.records:
            if not self.record(*reference.split(":", 1)):
                raise Refused(400, "missing_reference", records=[reference])
        for material in found.materials:
            if material not in kept and not self.available(material):
                raise Refused(400, "missing_reference", records=["material:" + material])
        need(all(member in members for member in found.members), "owner")

    def _verify(self, record, before, author, text):
        data, kind = record["data"], record["type"]
        old = before["data"] if before else None
        if kind == "round":
            return self._verify_round(record, before, author)
        if kind == "opinion":
            return self._verify_opinion(record, old, author, text)
        if author != self.lead and old is not None and author != old.get("owner") and self._reserved(kind, old, data):
            raise Refused(403, "not_responsible")
        if data is None:
            # An opinion that is still sealed stays unmentioned, or refusing would tell what it cites.
            users = [_key(other) for other in self.everything() if other["type"] != "signal"
                     and self.shown(other, author, record["at"]) and _key(record) in
                     validate(other["type"], {k: v for k, v in other["data"].items() if k not in STAMPED}).records]
            if users:
                raise Refused(409, "still_referenced", records=users)
            if kind == "option" and old.get("baseline"):
                self._require_baseline()
            if kind == "tranche" and old["status"] == "paid":
                raise Refused(409, "tranche_paid", records=[_key(record)])
            return
        lead = author == self.lead
        if kind in ("metric", "outlook"):
            need("subject" not in data or data["subject"] in self.named, "subject")
        if kind == "thesis" and old is not None:
            if "reason" not in data:
                raise Refused(400, "reason_required", "reason")
        elif kind == "condition" and data.get("met") and not (
                old and old.get("met") and all(old.get(key) == data.get(key) for key in ("kind", "rule", "metReason"))):
            if old is None and not lead and author != data["owner"]:
                raise Refused(403, "not_responsible")
            opened = [_key(item) for item in self.current("task") if item["data"]["blocking"] and item["data"]["state"] == "open"]
            if opened:
                raise Refused(409, "blocking_open", records=opened)
            if not self.fulfilled(record):
                raise Refused(409, "evidence_insufficient")
        elif kind == "metric" and old is not None:
            if (any(old.get(key) != data.get(key) for key in ("unit", "currency", "scope", "span"))
                    and (any(item["data"]["metric"] == record["id"] for item in self.current("observation"))
                         # An expectation can't be changed any more, so its numbers keep the unit they were written in.
                         or any(entry["metric"] == record["id"] for item in self.current("preview") for entry in item["data"]["items"]))):
                raise Refused(409, "metric_in_use", records=[_key(record)])
        elif kind == "observation":
            if (old and old["confirmed"] and old["kind"] == "actual" and "correction" not in data
                    and any(old.get(key) != data.get(key) for key in VALUE_FIELDS)):
                raise Refused(400, "correction_required", "correction")
            # What a person changed is no longer what the source reported.
            need(old is None or "feed" not in data or data["feed"] != old.get("feed")
                 or all(old.get(key) == data.get(key) for key in ("metric", "period", "value", "missing")), "feed")
            self._refuse_twins(record, "duplicate_observation", self._observation_identity)
        elif kind == "variance":
            self._refuse_twins(record, "duplicate_variance", lambda value: (value["metric"], period_index(value["period"])))
        elif kind == "promise":
            need(old is None or "reason" in data or old["status"] == data["status"], "reason")
        elif kind == "report" and "material" in data and not lead:
            # What a text was made from decides who may read it. Otherwise anyone could take a material from the others.
            material = self.materials.get(data["material"])
            same = old is not None and old.get("material") == data["material"] and set(data["materials"]) <= set(old["materials"])
            if not same and material and material.get("owner", author) != author:
                raise Refused(403, "not_owner")
        elif kind == "calculation":
            self._verify_units(data)
        elif kind == "investigation":
            self._verify_plan(record, old, data)
        elif kind == "evidence":
            material = self.materials.get(data["material"])
            body = text(material) if material and self.readable(data["material"]) else None
            if body is None:
                raise Refused(400, "missing_reference", "material")
            need(quote(body, data["position"]) is not None, "position")
            if "verdict" in data and data["verdict"] != (old or {}).get("verdict"):
                owners = [self.record("condition", link["data"]["target"]["id"])["data"]["owner"] for link in self.current("link")
                          if link["data"]["evidence"] == record["id"] and link["data"]["target"]["type"] == "condition"
                          and self.record("condition", link["data"]["target"]["id"])]
                if not lead and author not in owners:
                    raise Refused(403, "not_responsible")
        elif kind == "link":
            self._refuse_twins(record, "duplicate_link", lambda value: (value["evidence"], value["target"]))
        elif kind == "option":
            need(self.kind != "competition", "type")
            if (old or {}).get("baseline") and not data.get("baseline"):
                self._require_baseline()
        elif kind == "memo":
            need(self.kind == "enterprise", "type")
        elif kind == "tranche":
            self._verify_tranche(record, old, data)
        elif kind == "decision":
            need(data["kind"] != "resolution" or self.kind == "enterprise", "kind")
            need(data["kind"] != "diary" or self.kind != "enterprise", "kind")
            need("action" not in data or (data["action"] in RESPONSES) == (self.kind == "competition"), "action")
            if "renews" in data:
                earlier = self.record("decision", data["renews"])
                need(earlier["data"]["kind"] == "resolution" and earlier["seq"] < record["seq"], "renews")
            if data.get("conclusion") == "approved" and self.blocking():
                raise Refused(409, "blocking_open", records=map(_key, self.blocking()))
        if kind == "finding" and (old is None or any(old.get(key) != data[key] for key in ("investigation", "step"))):
            need(any(step["key"] == data["step"] for step in self.record("investigation", data["investigation"])["data"]["steps"]), "step")
        if kind == "suggestion" or kind == "finding" and "material" in data and (
                old is None or any(old.get(key) != data[key] for key in ("material", "position", "text"))):
            material = self.materials.get(data["material"])
            body = text(material) if material and self.readable(data["material"]) else None
            need(body is not None and quote(body, data["position"]) is not None, "position")

    def _verify_tranche(self, record, old, data):
        """Records money and moves none. Whoever pays before the conditions are met says why."""
        need(self.kind == "enterprise", "type")
        # A condition of another purpose, once met, speaks against the plan.
        for key in set(data.get("conditions", ())) - set((old or {}).get("conditions", ())):
            need(self.record("condition", key)["data"]["purpose"] == "prerequisite", "conditions")
        paid = old is not None and old["status"] == "paid"
        if paid and "correction" not in data and any(old.get(key) != data.get(key) for key in PAID_FIELDS):
            raise Refused(400, "correction_required", "correction")
        if data["status"] != "paid":
            return
        need(data["paidOn"] <= day(record["at"], self.zone), "paidOn")
        if "override" in data or paid and old.get("conditions") == data.get("conditions"):
            return
        unmet = [item for item in (self.record("condition", key) for key in data.get("conditions", ())) if not self.fulfilled(item)]
        if unmet:
            raise Refused(409, "conditions_open", "override", [_key(item) for item in unmet])

    def _verify_round(self, record, before, author):
        """A round fixes the question, the materials, the reviewers and the deadline. It can only be cancelled."""
        data, at = record["data"], record["at"]
        if author != self.lead:
            raise Refused(403, "not_responsible")
        if before is None:
            need("cancelled" not in data, "cancelled")
            need(data["due"] >= day(at, data["timezone"]), "due")
            return
        fixed = lambda value: {key: field for key, field in value.items() if key != "cancelled"}
        if data is None or "cancelled" not in data or fixed(data) != fixed(before["data"]):
            raise Refused(409, "append_only", records=[_key(record)])
        if "cancelled" in before["data"] or self.opened(before, at):
            raise Refused(409, "round_closed", records=[_key(record)])

    def _verify_opinion(self, record, old, author, text):
        """First opinions are written without seeing the others, and none changes once it is submitted."""
        data, at, earlier = record["data"], record["at"], self.versions("opinion", record["id"])[:-1]
        if earlier and earlier[-1]["author"] != author:
            raise Refused(403, "not_responsible")
        if old and old["state"] == "submitted":
            raise Refused(409, "append_only", records=[_key(record)])
        if data is None:
            return
        need(old is None or old["round"] == data["round"], "round")
        review = self.record("round", data["round"])
        if "cancelled" in review["data"]:
            raise Refused(409, "round_closed", records=[_key(review)])
        if "to" in data:
            answered = self.record("opinion", data["to"])["data"]
            need(answered["round"] == data["round"] and answered["state"] == "submitted" and "to" not in answered, "to")
            need(data["point"] < len(answered["points"]), "point")
            if not self.opened(review, at):
                raise Refused(409, "round_sealed", records=[_key(review)])
        elif "model" in data:
            need(set(data["materials"]) <= set(review["data"]["materials"]), "materials")
            for item in data["points"]:
                if "material" in item:
                    material = self.materials.get(item["material"])
                    body = text(material) if material and self.readable(item["material"]) else None
                    need(body is not None and quote(body, item["position"]) is not None, "points.position")
        else:
            role = next((item["role"] for item in review["data"]["reviewers"] if item["member"] == author), None)
            if role is None:
                raise Refused(403, "not_reviewer")
            need(data["role"] == role, "role")
            if self.opened(review, at, without=record["id"]):
                raise Refused(409, "round_closed", records=[_key(review)])
            twins = [_key(item) for item in self.first_opinions(review["id"]) if item["author"] == author and item["id"] != record["id"]]
            if twins:
                raise Refused(409, "duplicate_opinion", records=twins)

    def naming(self, subject):
        """Current records about one subject. It can't leave the project before them."""
        return [_key(item) for kind in ("metric", "outlook") for item in self.current(kind) if item["data"].get("subject") == subject]

    def _verify_units(self, data):
        """Amounts are only added up in one unit. Converting is left to the person, who can note the rate and its date."""
        for items in [data["inputs"]] + [item["changes"] for item in data.get("scenarios", [])]:
            for item in items:
                if "observation" not in item or item["key"] == "shares":
                    continue
                metric = self.record("metric", self.record("observation", item["observation"])["data"]["metric"])["data"]
                if metric["unit"] != data["unit"] or metric.get("currency") != data.get("currency"):
                    raise Refused(409, "unit_mismatch", item["key"], ["observation:" + item["observation"]])

    def _verify_plan(self, record, old, data):
        """What was approved is what runs. Later rounds may only add questions to materials that were approved."""
        state = data["state"]
        if old is None:
            need(state == "draft", "state")
            return
        if state not in MOVES[old["state"]]:
            raise Refused(409, "investigation_state", "state", [_key(record)])
        # Two computers working on one plan would pay for each step twice. Anyone may stop it.
        if (old["state"] == "running" and state != "stopped" and old.get("lease", 0) > record["at"]
                and data.get("device") != old.get("device")):
            raise Refused(409, "investigation_running", "device", [_key(record)])
        if old["state"] == "draft":
            if state == "approved":
                self._verify_queries(data, data["steps"])
            return
        plan = lambda step: tuple(step.get(key) for key in STEP_PLAN)
        before, after = list(map(plan, old["steps"])), list(map(plan, data["steps"]))
        approved = {name for step in old["steps"] for name in step.get("materials", ())}
        added = data["steps"][len(before):]
        if (any(old.get(key) != data.get(key) for key in ("question", "limits", "model", "entity")) or after[:len(before)] != before
                or any(step["kind"] != "materials" or step["round"] < 2 or not set(step["materials"]) <= approved for step in added)
                or added and old["state"] != "running"):
            raise Refused(409, "plan_locked", "steps", [_key(record)])
        # What was spent and finished stays so.
        need(decimal(data["cost"]) >= decimal(old["cost"]), "cost")
        need(data["elapsed"] >= old["elapsed"] and data["round"] >= old["round"], "elapsed")
        need(all(step["state"] not in ("done", "skipped") or step["state"] == now["state"]
                 for step, now in zip(old["steps"], data["steps"])), "steps")
        if state == "running" and old["state"] != "running":
            self._verify_queries(data, [step for step in data["steps"] if step["state"] not in ("done", "skipped")])

    def _verify_queries(self, data, steps):
        for step in steps:
            if "query" in step:
                if not self.external:
                    raise Refused(409, "external_off", "external")
                if spoken(self.secrets, "\n".join([step["query"], step["question"], data.get("entity", "")])):
                    raise Refused(409, "secret_in_query", "query")

    @staticmethod
    def _reserved(kind, old, data):
        """True for a change that only the lead or the person responsible so far may make."""
        def differs(*keys):
            return any(old.get(key) != data.get(key) for key in keys)

        if kind == "thesis":
            return data is not None and differs("owner", "status")
        if kind == "task":
            return old["blocking"] and old["state"] == "open" and (data is None or differs("owner", "blocking", "state"))
        if kind != "condition":
            return False
        if data is None:
            return bool(old.get("blocking"))
        return (bool(old.get("blocking")) and not data.get("blocking") or differs("owner")
                or bool(data.get("met")) and differs("met", "metReason", "text", "kind", "rule"))

    def _refuse_twins(self, record, reason, identity):
        mine = identity(record["data"])
        twins = [_key(item) for item in self.current(record["type"]) if item["id"] != record["id"] and identity(item["data"]) == mine]
        if twins:
            raise Refused(409, reason, records=twins)

    def _observation_identity(self, data):
        metric = self.record("metric", data["metric"])["data"]
        period = data["period"]
        return (data["metric"], period["type"], period["year"], period["n"], data["kind"], data.get("scenario"),
                data.get("scope", metric["scope"]), data.get("span", metric["span"]))

    def _require_baseline(self):
        if self.kind == "enterprise" and not any(item["data"].get("baseline") for item in self.current("option")):
            raise Refused(409, "baseline_required")

    def blocking(self):
        """Open items that keep a resolution from being a plain approval."""
        return ([item for item in self.current("task") if item["data"]["blocking"] and item["data"]["state"] == "open"]
                + [item for item in self.current("condition") if item["data"].get("blocking") and not self.fulfilled(item)])

    def snapshot(self, excluding, now):
        """Opinions that are still sealed are left out, also those of the person who writes."""
        records = sorted((item for item in self.everything() if _key(item) != excluding and self.shown(item, None, now)), key=_key)
        return {"records": [[item["type"], item["id"], item["rev"]] for item in records],
                "materials": [[key, item["digest"]] for key, item in sorted(self.materials.items()) if not item["withdrawn"]],
                # Subjects have no versions of their own, so what they were called is kept here.
                **({"subjects": [[key, name] for key, name in sorted(self.named.items())]} if self.named else {})}

    # Independent review

    def first_opinions(self, review):
        """What people wrote in the first round of a review, drafts included. Opinions of a model are apart."""
        return [item for item in self.current("opinion") if item["data"]["round"] == review
                and "to" not in item["data"] and "model" not in item["data"]]

    def submitted(self, review):
        return [item for item in self.first_opinions(review["id"]) if item["data"]["state"] == "submitted"]

    def opened(self, review, now, without=None):
        """True once everyone has submitted or the deadline has passed. Nobody can open a round earlier, the lead neither."""
        if "cancelled" in review["data"]:
            return False
        if day(now, review["data"]["timezone"]) > review["data"]["due"]:
            return True
        return sum(item["id"] != without for item in self.submitted(review)) >= len(review["data"]["reviewers"])

    def waiting(self, review, record):
        """True when the round had not opened yet when this record was written."""
        return (day(record["at"], review["data"]["timezone"]) <= review["data"]["due"]
                and sum(item["seq"] < record["seq"] for item in self.submitted(review)) < len(review["data"]["reviewers"]))

    def cited_as(self, key, seq):
        """The evidence as it was when something cited it. Changing it later doesn't change what was meant."""
        return next((item for item in reversed(self.versions("evidence", key)) if item["seq"] < seq and item["data"]), None)

    def shown(self, record, viewer, now):
        """Whether someone may see this version. Drafts belong to their author, also after the round has opened."""
        if record["type"] != "opinion" or record["author"] == viewer:
            return True
        if record["data"] is None or record["data"]["state"] == "draft":
            return False
        review = self.record("round", record["data"]["round"])
        return review is not None and self.opened(review, now)

    def viewed(self, viewer, now):
        """The project as one participant may see it. A material they aren't allowed to see is missing altogether."""
        other = self.fork()
        for key in [key for key in self.history if key[0] == "opinion"]:
            versions = [item for item in self.history[key] if self.shown(item, viewer, now)]
            if versions:
                other.history[key], other.latest["opinion"][key[1]] = versions, versions[-1]
            else:
                del other.history[key], other.latest["opinion"][key[1]]
        other.whole, other.veiled = self, self.unseen(viewer)
        other.materials = {key: item for key, item in self.materials.items() if self.allowed(key, viewer)}
        return other

    def allowed(self, material, viewer):
        """The lead and the person who put a material in always see it. A report needs all it was made from."""
        items = [self.materials[key] for key in self.origins(material) if key in self.materials]
        return viewer == self.lead or all(not item.get("viewers") or viewer == item["owner"] or viewer in item["viewers"] for item in items)

    # Figures derived from records

    def calculate(self, data):
        used = {}

        def figure(key):
            item = self.record("observation", key)
            used[key] = item["rev"]
            if self.locked(item):
                return None, "withdrawn"
            if "missing" in item["data"]:
                return None, item["data"]["missing"]
            if item["data"]["kind"] == "actual" and not item["data"]["confirmed"]:
                return None, "unconfirmed"
            return Decimal(item["data"]["value"]), ""

        result = analysis.compute(data, figure)
        return dict(result, used=[[key, used[key]] for key in sorted(used)])

    def sealed(self, calculation):
        """True for a version whose result came from a figure that can no longer be shown."""
        used = ((calculation["data"] or {}).get("result") or {}).get("used", [])
        return any(self.versions("observation", key) and self.locked(self.versions("observation", key)[-1]) for key, _ in used)

    def outdated(self, calculation):
        """The figures it used have changed since, or the formula has."""
        result = calculation["data"]["result"]
        return result["formula"] != analysis.FORMULA or any(
            self.record("observation", key) is None or self.last_change("observation", key, VALUE_FIELDS) > rev for key, rev in result["used"])

    @staticmethod
    def _table(versions):
        rows = defaultdict(list)
        for item in versions:
            rows[item["data"]["metric"], item["data"]["kind"], period_index(item["data"]["period"])].append(item)
        return rows

    def _known(self, table, metric, index, kind="actual", basis=None):
        """What is recorded about one metric in one period, under the metric's own basis."""
        basis, found = basis or self.record("metric", metric)["data"], table.get((metric, kind, index), [])
        item = next((item for item in found if all(item["data"].get(key, basis[key]) == basis[key] for key in ("scope", "span"))), None)
        if item is None:
            return dict(state="basis" if found else "unrecorded")
        data = item["data"]
        state = ("withdrawn" if self.locked(item) else data["missing"] if "missing" in data
                 else "unconfirmed" if kind == "actual" and not data["confirmed"] else "value")
        return dict(state=state, observation=item["id"], rev=item["rev"], **(dict(value=data["value"]) if state == "value" else {}))

    def pointed(self, record, wanted="observation"):
        """The versions a snapshot points at, of figures unless another type is named."""
        return [item for kind, key, rev in record["data"]["snapshot"]["records"] if kind == wanted
                for item in self.versions(kind, key) if item["rev"] == rev and item["data"]]

    def _seen(self, preview):
        """The metrics whose result had been recorded in any form before the expectation was written, or with it."""
        period, pointed = period_index(preview["data"]["period"]), {(item["id"], item["rev"]) for item in self.pointed(preview)}
        found = set()
        for (kind, key), versions in self.history.items():
            if kind != "observation":
                continue
            for item in versions:
                data = item["data"]
                if (data and data["kind"] == "actual" and "value" in data and period_index(data["period"]) == period
                        and (item["seq"] < preview["seq"] or (key, item["rev"]) in pointed)):
                    metric = self.record("metric", data["metric"])
                    if metric and all(data.get(name, metric["data"][name]) == metric["data"][name] for name in ("scope", "span")):
                        found.add(data["metric"])
        return found

    def compare(self, preview):
        """Results beside what was frozen before them. Earlier figures keep the version of that moment."""
        kind, index = period_index(preview["data"]["period"])
        frozen, live, rows = self._table(self.pointed(preview)), self._table(self.current("observation")), []
        seen = self._seen(preview)
        for item in preview["data"]["items"]:
            percent = self.record("metric", item["metric"])["data"]["unit"] == "%"
            actual = self._known(live, item["metric"], (kind, index))
            row = dict(metric=item["metric"], actual=actual, expected=analysis.difference(actual, item.get("expected"), percent),
                       guidance=analysis.guided(actual, item))
            for name, back in (("previous", 1), ("yearAgo", PERIODS[kind])):
                then = self._known(frozen, item["metric"], (kind, index - back))
                now = self._known(live, item["metric"], (kind, index - back))
                if now.get("value") != then.get("value") and now["state"] == "value":
                    then = dict(then, revised=now["value"])
                row[name] = dict(then, **(analysis.difference(actual, then.get("value"), percent) or {}))
            row["late"] = item["metric"] in seen
            rows.append(row)
        return rows

    def plan(self):
        """Forecasts beside results. An enterprise project measures against what the last approval rested on."""
        approval = next((item for item in reversed(self.current("decision")) if item["data"].get("conclusion") in ("approved", "conditional")), None)
        forecast = lambda item: item["data"]["kind"] == "forecast"
        # Changing or deleting a forecast afterwards doesn't take it out of what was approved.
        approved = {item["id"]: item for item in self.pointed(approval) if forecast(item)} if approval else {}
        bases = {item["id"]: item["data"] for item in self.pointed(approval, "metric")} if approval else {}
        reasons = {(item["data"]["metric"], period_index(item["data"]["period"])): item["id"] for item in self.current("variance")}
        live, rows = self._table(self.current("observation")), []
        for item in [*approved.values(), *(item for item in self.current("observation") if forecast(item) and item["id"] not in approved)]:
            data, metric, period = item["data"], item["data"]["metric"], period_index(item["data"]["period"])
            now = self.record("metric", metric)
            basis = bases[metric] if item["id"] in approved else now["data"]
            if any(data.get(key, basis[key]) != basis[key] for key in ("scope", "span")):
                continue
            planned = self._known(self._table([item]), metric, period, "forecast", basis)
            actual = self._known(live, metric, period, basis=basis)
            if now and any(now["data"].get(key) != basis.get(key) for key in ("unit", "currency")) and actual["state"] != "unrecorded":
                actual = dict(state="basis")
            rows.append(dict(metric=metric, period=data["period"], plan=planned, approved=item["id"] in approved, actual=actual,
                             difference=analysis.difference(actual, planned.get("value"), basis["unit"] == "%"),
                             variance=reasons.get((metric, period), "")))
        return sorted(rows, key=lambda row: (row["metric"], row["period"]["end"], row["plan"]["observation"]))

    # Signals

    def _settle(self, staged, now):
        """Saving a judgement or decision that names a signal, or confirming its condition, settles the reminder."""
        handled = {item["data"]["signal"] for item in staged if item["type"] in ("thesis", "decision")
                   and item["data"] and "signal" in item["data"]}
        met = {item["id"] for item in staged if item["type"] == "condition" and item["data"] and self.fulfilled(item)}
        handled |= {item["id"] for item in self.open_signals() if item["data"]["condition"] in met}
        found = [self.record("signal", key) for key in sorted(handled)]
        return [self._restate(item, "resolved", now) for item in found if item["data"]["standing"] == "current"]

    def open_signals(self):
        return [item for item in self.current("signal") if item["data"]["standing"] == "current"]

    def _restate(self, signal, standing, now):
        record = dict(type="signal", id=signal["id"], rev=signal["rev"] + 1, at=now, author="system", seq=self.seq + 1,
                      data=dict(signal["data"], standing=standing))
        self.add(record)
        return record

    def refresh_signals(self, now):
        """Evaluates every condition against the current records and returns what changed."""
        produced, known, actual = [], defaultdict(list), self.actual()
        for item in self.current("signal"):
            known[item["data"]["condition"]].append(item)
        for condition in self.current("condition"):
            signals = known.pop(condition["id"], [])
            opened = [item for item in signals if item["data"]["standing"] == "current"]
            outcome, window, subjects = self.evaluate(condition, actual)
            rule_rev = self.last_change("condition", condition["id"], ("kind", "rule"))
            periods = [cell["period"] for cell in window]
            if self.fulfilled(condition) or outcome not in ("unverified", "triggered", "ready"):
                for item in opened:
                    if outcome in ("empty", "counting") or item["data"]["ruleRev"] != rule_rev or item["data"]["periods"] == periods:
                        produced.append(self._restate(item, "withdrawn", now))
                continue
            parts = [cell["period"] + "=" + (f"{cell['observation']}@{cell['revision']}" if cell["observation"] else "-")
                     + ("!" if cell["state"] in ("withdrawn", "restricted") else "") for cell in window]
            key = "s-" + digest("|".join([condition["id"], str(rule_rev), outcome, *parts, *subjects]))[:24]
            produced += [self._restate(item, "superseded", now) for item in opened if item["id"] != key]
            earlier = self.record("signal", key)
            if earlier:
                # The same figures again. Remind only if this reminder lapsed without being handled.
                if earlier["data"]["standing"] in ("superseded", "withdrawn"):
                    produced.append(self._restate(earlier, "current", now))
                continue
            # Losing sight of a figure is not a correction by the company.
            corrected = all(cell["state"] not in ("withdrawn", "restricted") for cell in window) and any(
                item["data"]["result"] == "triggered" and item["data"]["ruleRev"] == rule_rev
                and item["data"]["periods"] == periods for item in signals)
            cells = []
            for cell in window:
                entry = dict(period=cell["period"], state=cell["state"])
                if cell["observation"]:
                    entry.update(observation=cell["observation"], rev=cell["rev"])
                if cell["value"] is not None:
                    entry["value"] = cell["value"]
                cells.append(entry)
            record = dict(type="signal", id=key, rev=1, at=now, author="system", seq=self.seq + 1, data=dict(
                condition=condition["id"], ruleRev=rule_rev, result=outcome, periods=periods, window=cells,
                subjects=subjects, corrected=corrected, standing="current"))
            self.add(record)
            produced.append(record)
        for items in known.values():
            for item in sorted(items, key=lambda value: value["id"]):
                if item["data"]["standing"] == "current":
                    produced.append(self._restate(item, "withdrawn", now))
        return produced

    # Looking back

    def _settled(self):
        """Decisions that were looked back on. An outcome can set another day, which ends when the next one is written.
        Correcting a decision isn't looking back on it."""
        found, latest = set(), {}
        for item in self.current("decision"):
            if item["data"]["kind"] == "outcome":
                about = item["data"]["about"]
                found |= {about, latest.get(about)}
                latest[about] = item["id"]
        return found - {None}

    def passed(self):
        """The last resolution when it was a no or not yet, with the last look back and the day of the next one."""
        decisions = self.current("decision")
        # Older resolutions may be entered after newer ones.
        last = max((item for item in decisions if item["data"]["kind"] == "resolution"),
                   key=lambda item: (item["data"].get("date") or day(item["at"], self.zone), item["seq"]), default=None)
        if last is None or last["data"]["conclusion"] not in ("rejected", "deferred"):
            return None
        outcome = next((item for item in reversed(decisions) if item["data"]["kind"] == "outcome" and item["data"]["about"] == last["id"]), None)
        return dict(decision=last, outcome=outcome, next=(outcome or last)["data"].get("nextReview", ""))

    # Money

    def funding(self):
        """Totals per currency, never converted. Everyone in the project sees them, as they see its other figures.
        This and the records are the places to change if that should ever differ."""
        totals = {}
        for item in self.current("tranche"):
            data = item["data"]
            if data["status"] in FUNDED:
                row = totals.setdefault(data["currency"], dict.fromkeys(FUNDED, Decimal(0)))
                row[data["status"]] += decimal(data["amount"])
        return [dict(currency=currency, **{name: _plain(value) for name, value in row.items()}) for currency, row in sorted(totals.items())]

    def ready(self, tranche):
        """The day the last condition was confirmed, when that happened after the tranche was last written."""
        found = [self.record("condition", key) for key in tranche["data"].get("conditions", ())]
        if not found or not all(item["data"].get("met") for item in found):
            return None
        last = max(found, key=lambda item: item["seq"])
        return day(last["at"], self.zone) if last["seq"] > tranche["seq"] else None

    # Due items

    def due(self, today, viewer=None):
        """Computed on read, so nothing is missed while no client was running."""
        found = []

        def add(item, field):
            if item["data"].get(field, "9999") <= today:
                found.append(dict(record=item, date=item["data"][field], key=f"due:{_key(item)}:{item['data'][field]}"))

        for item in self.current("thesis"):
            if item["data"]["status"] not in ("refuted", "retired"):
                add(item, "nextReview")
        for item in self.current("task"):
            if item["data"]["state"] == "open":
                add(item, "due")
        for item in self.current("event"):
            if item["data"]["status"] in ("expected", "confirmed", "postponed"):
                add(item, "date")
        for item in self.current("promise"):
            if item["data"]["status"] in ("open", "revised"):
                add(item, "due")
        for item in self.current("variance"):
            add(item, "due")
        for item in self.current("round"):
            # An opinion is asked for from the first day on, not only on the last.
            if ("cancelled" not in item["data"] and item["data"]["due"] >= today
                    and any(other["member"] == viewer for other in item["data"]["reviewers"])
                    and all(other["author"] != viewer for other in self.submitted(item))):
                found.append(dict(record=item, date=item["data"]["due"], key=f"due:{_key(item)}:{item['data']['due']}"))
        for item in self.current("tranche"):
            if item["data"]["status"] in ("planned", "reserved", "committed"):
                ready = self.ready(item)
                if ready and item["data"].get("due", "9999") > today:
                    found.append(dict(record=item, date=ready, key=f"due:{_key(item)}:{ready}"))
                else:
                    add(item, "due")
        settled = self._settled()
        for item in self.current("decision"):
            if item["id"] not in settled:
                add(item, "nextReview")
        return sorted(found, key=lambda item: (item["date"], item["key"]))


def _plain(value):
    """Without an exponent or trailing zeros."""
    text = format(value, "f")
    return text.rstrip("0").rstrip(".") if "." in text else text


def _key(record):
    return record["type"] + ":" + record["id"]
